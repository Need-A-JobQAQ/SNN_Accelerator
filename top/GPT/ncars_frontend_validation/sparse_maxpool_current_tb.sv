`timescale 1ns/1ps
module sparse_maxpool_current_tb;
    `include "cases.vh"
    reg clk=0; always #5 clk=~clk;
    reg rst_n=0,flush=0;
    reg conv_valid=0,frame_done=0,write_start=0;
    reg [9:0] conv_addr=0;
    reg [103:0] conv_data=0;
    wire conv_ready,pool_valid,pool_done,write_ready,write_busy;
    wire [7:0] pool_addr;
    wire [103:0] pool_data;
    wire [3:0] pool_mask;
    wire [1:0] bank_valid;
    wire write_sel,read_sel,read_ready,read_busy;
    reg read_start=0,release_read=0;
    reg [3:0] rd_en=0;
    reg [31:0] rd_addr=0;
    wire [103:0] rd_data;
    wire [3:0] rd_valid;
    wire [1023:0] bitmap;
    integer cycle=0,wframe=0,rframe=0,input_index=0,pixel=0,ch=0,check_index=0;
    integer zero_reads=0,negative_reads=0,output_stalls=0,input_stalls=0,write_count=0;
    reg producer_done=0,consumer_done=0;
    reg [10:0] counts [0:CASE_COUNT-1];
    reg [9:0] input_addr [0:CASE_COUNT*1024-1];
    reg [103:0] input_data [0:CASE_COUNT*1024-1];
    reg signed [25:0] golden_pool [0:CASE_COUNT*1024-1];
    reg seen [0:1023];
    reg prev_stall=0;
    reg [7:0] held_addr;
    reg [103:0] held_data;
    reg [3:0] held_mask;
    string data_dir;
    string wave_path;
    initial if($value$plusargs("VCD=%s",wave_path)) begin
        $dumpfile(wave_path); $dumpvars(1,sparse_maxpool_current_tb);
    end
    always @(posedge clk) if(wframe==4) $dumpoff;
    wire pool_ready=write_busy && (cycle%197 < 110);
    always @(posedge clk) cycle<=cycle+1;
    sparse_signed_maxpool2x2_4ch pool(
        .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_conv_valid(conv_valid),.o_conv_ready(conv_ready),
        .i_conv_addr(conv_addr),.i_conv_data(conv_data),.i_frame_done(frame_done),
        .o_pool_valid(pool_valid),.i_pool_ready(pool_ready),.o_pool_addr(pool_addr),
        .o_pool_data(pool_data),.o_pool_write_mask(pool_mask),.o_frame_done(pool_done));
    conv_current_pingpong_buffer_4ch current_buffer(
        .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_write_start(write_start),.o_write_ready(write_ready),
        .o_write_busy(write_busy),.i_current_wr_en(pool_mask & {4{pool_valid&&pool_ready}}),
        .i_current_wr_addr(pool_addr),.i_current_wr_data(pool_data),.i_current_wr_done(pool_done),
        .i_read_start(read_start),.o_read_ready(read_ready),.o_read_busy(read_busy),
        .i_release_read_buffer(release_read),.i_current_rd_en(rd_en),.i_current_rd_addr(rd_addr),
        .o_current_rd_data(rd_data),.o_current_rd_valid(rd_valid),.o_current_valid_bitmap(bitmap),
        .o_buffer_valid_bits(bank_valid),.o_write_buffer_sel(write_sel),.o_read_buffer_sel(read_sel));
    `include "check_bank_tasks.vh"

    always @(posedge clk) if(rst_n && !flush) begin
        if(prev_stall && (!pool_valid || pool_addr!==held_addr || pool_data!==held_data || pool_mask!==held_mask))
            $fatal(1,"pool output changed while stalled");
        prev_stall=pool_valid&&!pool_ready;
        held_addr=pool_addr; held_data=pool_data; held_mask=pool_mask;
        if(prev_stall) output_stalls=output_stalls+1;
        if(conv_valid&&!conv_ready) input_stalls=input_stalls+1;
        if(pool_valid&&pool_ready) begin
            if(pool_mask==0) $fatal(1,"empty write request");
            for(ch=0;ch<4;ch=ch+1) begin
                check_index=ch*256+pool_addr;
                if(pool_mask[ch]) begin
                    if(seen[check_index] || golden_pool[wframe*1024+check_index]==0 ||
                       $signed(pool_data[(3-ch)*26 +:26]) !== golden_pool[wframe*1024+check_index])
                        $fatal(1,"pool output frame=%0d ch=%0d addr=%0d",wframe,ch,pool_addr);
                    seen[check_index]=1; write_count=write_count+1;
                end else if(golden_pool[wframe*1024+check_index]!=0)
                    $fatal(1,"missing channel write");
            end
        end
        if(pool_done) begin
            for(check_index=0;check_index<1024;check_index=check_index+1)
                if(seen[check_index] !== (golden_pool[wframe*1024+check_index]!=0))
                    $fatal(1,"incomplete sparse pool frame=%0d index=%0d",wframe,check_index);
            $display("POOL_PASS frame=%0d",wframe);
        end
    end
    initial begin
        if(!$value$plusargs("DATA_DIR=%s",data_dir)) $fatal(1,"DATA_DIR");
        $readmemh({data_dir,"/count.mem"},counts);
        $readmemh({data_dir,"/addr.mem"},input_addr);
        $readmemh({data_dir,"/data.mem"},input_data);
        $readmemh({data_dir,"/golden_pool.mem"},golden_pool);
        repeat(4) @(negedge clk); rst_n=1;
        fork
            begin
                for(wframe=0;wframe<CASE_COUNT;wframe=wframe+1) begin
                    wait(write_ready);
                    @(negedge clk); write_start=1;
                    for(pixel=0;pixel<1024;pixel=pixel+1) seen[pixel]=0;
                    @(negedge clk); write_start=0;
                    for(input_index=0;input_index<counts[wframe];input_index=input_index+1) begin
                        if(input_index%7==0) repeat(2) @(negedge clk);
                        conv_addr=input_addr[wframe*1024+input_index];
                        conv_data=input_data[wframe*1024+input_index];
                        conv_valid=1;
                        @(posedge clk);
                        while(!conv_ready) @(posedge clk);
                        @(negedge clk); conv_valid=0;
                    end
                    frame_done=1;
                    @(negedge clk); frame_done=0;
                    wait(pool_done); @(posedge clk); @(negedge clk);
                end
                producer_done=1;
            end
            begin
                wait(bank_valid==2'b11);
                repeat(12) begin @(posedge clk); if(write_ready) $fatal(1,"full banks accepted write"); end
                for(rframe=0;rframe<CASE_COUNT;rframe=rframe+1) read_frame(rframe);
                consumer_done=1;
            end
        join
        // 中途取消未结束的窗口，再读回一个空帧，检查flush和旧数据隔离。
        @(negedge clk);wframe=0;
        for(pixel=0;pixel<1024;pixel=pixel+1) seen[pixel]=0;
        wait(write_ready);
        @(negedge clk);write_start=1;
        @(negedge clk);write_start=0;conv_valid=1;conv_addr=0;conv_data={4{26'd7}};
        @(posedge clk);
        while(!conv_ready) @(posedge clk);
        @(negedge clk);conv_valid=0;flush=1;
        @(negedge clk);flush=0;
        if(bank_valid!=0 || read_busy || pool_valid) $fatal(1,"flush failed");
        wait(write_ready);
        @(negedge clk);write_start=1;
        @(negedge clk);write_start=0;frame_done=1;
        @(negedge clk);frame_done=0;
        wait(pool_done);@(posedge clk);@(negedge clk);
        read_frame(0);
        if(!producer_done||!consumer_done||output_stalls==0||input_stalls==0||negative_reads==0||zero_reads==0)
            $fatal(1,"missing coverage");
        $display("PASS pool_frames=%0d flush_frames=1 writes=%0d output_stalls=%0d input_stalls=%0d zero_reads=%0d negative_reads=%0d",
                 CASE_COUNT,write_count,output_stalls,input_stalls,zero_reads,negative_reads);
        $finish;
    end
    initial begin #200000000; $fatal(1,"pool timeout wframe=%0d rframe=%0d",wframe,rframe); end
endmodule
