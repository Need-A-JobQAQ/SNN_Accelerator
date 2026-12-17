`timescale 1ns/1ps
module current_bram_tb;
    reg clk=0; always #5 clk=~clk;
    reg rst_n=0,flush=0,ws=0,wd=0,rs=0,release_buffer=0;
    reg [3:0] we=0,re=0;
    reg [7:0] wa=0;
    reg [31:0] ra=0;
    reg [103:0] data=0;
    wire wr,wb,rr,rb,wsel,rsel;
    wire [1:0] bv;
    wire [3:0] rv;
    wire [103:0] result;
    wire [1023:0] bitmap;
    integer f,a,c,reads=0,writes=0,zero_reads=0;
    integer lane_writes[0:3];
    reg signed [25:0] expected;
    string wave_path;
    conv_current_pingpong_buffer_4ch dut(
        .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_write_start(ws),.o_write_ready(wr),.o_write_busy(wb),
        .i_current_wr_en(we),.i_current_wr_addr(wa),.i_current_wr_data(data),.i_current_wr_done(wd),
        .i_read_start(rs),.o_read_ready(rr),.o_read_busy(rb),.i_release_read_buffer(release_buffer),
        .i_current_rd_en(re),.i_current_rd_addr(ra),.o_current_rd_data(result),.o_current_rd_valid(rv),
        .o_current_valid_bitmap(bitmap),.o_buffer_valid_bits(bv),.o_write_buffer_sel(wsel),.o_read_buffer_sel(rsel));
    // 两帧有数据后接两帧全零，分别复用原来的bank并检查旧值屏蔽。
    function automatic integer value_at(input integer frame,input integer channel,input integer address);
        if(frame<2 && address%7==channel) value_at=(channel%2 ? -1:1)*(frame*1000+channel*256+address+1);
        else value_at=0;
    endfunction
    task write_frame(input integer frame);
        begin
            wait(wr); @(negedge clk);ws=1; @(negedge clk);ws=0;
            if(wsel!==frame%2) $fatal(1,"write bank order");
            for(integer address=0;address<256;address=address+1) begin
                wa=address;we=0;
                for(integer channel=0;channel<4;channel=channel+1) begin
                    data[(3-channel)*26+:26]=value_at(frame,channel,address);
                    we[channel]=value_at(frame,channel,address)!=0;
                    if(we[channel]) begin writes=writes+1;lane_writes[channel]=lane_writes[channel]+1;end
                end
                @(negedge clk);
            end
            we=0;wd=1;@(negedge clk);wd=0;
        end
    endtask
    task read_frame(input integer frame);
        begin
            wait(rr);@(negedge clk);rs=1;@(negedge clk);rs=0;
            if(!rb || rsel!==frame%2) $fatal(1,"read bank order");
            for(integer address=0;address<256;address=address+1) begin
                for(integer channel=0;channel<4;channel=channel+1) begin
                    ra[(3-channel)*8+:8]=(address+channel*17)%256;
                    if(bitmap[channel*256+address] !== (value_at(frame,channel,address)!=0)) $fatal(1,"bitmap");
                end
                re=4'b1111;@(posedge clk);#1;
                if(rv!==re) $fatal(1,"synchronous read latency");
                for(integer channel=0;channel<4;channel=channel+1) begin
                    expected=value_at(frame,channel,ra[(3-channel)*8+:8]);
                    if($signed(result[(3-channel)*26+:26])!==expected) $fatal(1,"read mismatch frame=%0d ch=%0d addr=%0d",frame,channel,address);
                    reads=reads+1;if(expected==0) zero_reads=zero_reads+1;
                end
                @(negedge clk);re=0;
                @(posedge clk);#1;if(rv!=0) $fatal(1,"read enable not honored");
                @(negedge clk);
            end
            // 单独开关四个读口；被屏蔽通道不能产生read_valid。
            for(integer mask=0;mask<16;mask=mask+1) begin
                re=mask;@(posedge clk);#1;
                if(rv!==re) $fatal(1,"independent read enable");
                for(integer channel=0;channel<4;channel=channel+1) if(re[channel]) begin
                    expected=value_at(frame,channel,ra[(3-channel)*8+:8]);
                    if($signed(result[(3-channel)*26+:26])!==expected) $fatal(1,"masked read data");
                    reads=reads+1;if(expected==0) zero_reads=zero_reads+1;
                end
                @(negedge clk);
            end
            re=0;release_buffer=1;@(negedge clk);release_buffer=0;
        end
    endtask
    initial begin
        if($value$plusargs("VCD=%s",wave_path)) begin $dumpfile(wave_path);$dumpvars(1,current_bram_tb);end
        for(c=0;c<4;c=c+1) lane_writes[c]=0;
        repeat(4) @(negedge clk);rst_n=1;
        write_frame(0);write_frame(1);
        repeat(8) begin @(negedge clk);if(wr) $fatal(1,"full banks accepted new frame");end
        fork
            begin read_frame(0);read_frame(1);read_frame(2);read_frame(3);end
            begin write_frame(2);write_frame(3);end
        join
        if(bv!=0 || rb || wb) $fatal(1,"buffer release incomplete");
        for(c=0;c<4;c=c+1) $display("CHANNEL ch=%0d writes=%0d reads=1056",c,lane_writes[c]);
        $display("PASS bram_frames=4 banks=8 reads=%0d writes=%0d zero_reads=%0d",reads,writes,zero_reads);$finish;
    end
    initial begin #1000000;$fatal(1,"BRAM timeout");end
endmodule
