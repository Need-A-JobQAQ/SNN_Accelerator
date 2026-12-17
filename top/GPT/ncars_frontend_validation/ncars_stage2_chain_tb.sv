`timescale 1ns/1ps
module ncars_stage2_chain_tb;
    parameter SERIAL=0;
    parameter STALL_OUTPUT=1;
    `include "cases.vh"
    reg clk=0; always #5 clk=~clk;
    reg rst_n=0,flush=0,start=0;
    reg [1023:0] input_on=0,input_off=0;
    wire start_ready,frame_written;
    reg read_start=0,release_read=0;
    wire read_ready,read_busy,read_sel,write_sel;
    reg [3:0] rd_en=0;
    reg [31:0] rd_addr=0;
    wire [103:0] rd_data;
    wire [3:0] rd_valid;
    wire [1023:0] bitmap;
    wire [1:0] bank_valid;
    reg [1023:0] on_vectors[0:CASE_COUNT-1],off_vectors[0:CASE_COUNT-1];
    reg signed [25:0] golden_conv[0:CASE_COUNT*4096-1];
    reg signed [25:0] golden_pool[0:CASE_COUNT*1024-1];
    reg signed [25:0] actual_conv[0:4095];
    reg conv_seen[0:1023],pool_seen[0:1023];
    integer wframe=0,rframe=0,pixel=0,ch=0,index=0,cycle=0;
    integer zero_reads=0,negative_reads=0,input_stalls=0,output_stalls=0;
    integer process_count=0,event_count=0,frame_cycles=0,conv_cycles=0,conv_packets=0,frame_writes=0;
    integer total_cycles=0,total_conv_cycles=0,total_writes=0,last_conv_addr=-1;
    reg counting=0,conv_finished=0,prev_stall=0;
    reg [9:0] held_addr;
    reg [103:0] held_data;
    string data_dir;
    string wave_path;
    integer lane_writes[0:3],lane_reads[0:3],stat_ch;
    initial begin
        for(stat_ch=0;stat_ch<4;stat_ch=stat_ch+1) begin lane_writes[stat_ch]=0;lane_reads[stat_ch]=0;end
        if($value$plusargs("VCD=%s",wave_path)) begin
            $dumpfile(wave_path); $dumpvars(1,ncars_stage2_chain_tb);
        end
    end
    always @(posedge clk) if(rst_n) begin
        if(frame_written && wframe==1) $dumpoff;
        for(integer lane=0;lane<4;lane=lane+1) begin
            if(dut.pool_valid_w&&dut.pool_ready_w&&dut.pool_write_mask_w[lane]) lane_writes[lane]=lane_writes[lane]+1;
            if(read_busy&&rd_en[lane]) lane_reads[lane]=lane_reads[lane]+1;
        end
        if(dut.pool_done_w && (!dut.write_busy_w || dut.pool_valid_w)) $fatal(1,"unsafe pool completion");
        if(dut.pool_valid_w && !dut.write_busy_w) $fatal(1,"pool output without active writer");
    end
    wire process_w,advance_w,overflow_w;
    ncars_conv_maxpool_current #(
        .P_USE_9CYCLE(SERIAL),.P_KERNEL_ON_WEIGHTS_PACKED(WEIGHTS_ON),
        .P_KERNEL_OFF_WEIGHTS_PACKED(WEIGHTS_OFF)
    ) dut(
        .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_start(start),.o_start_ready(start_ready),
        .i_input_spike_vector_on(input_on),.i_input_spike_vector_off(input_off),
        .o_frame_written(frame_written),.i_read_start(read_start),.o_read_ready(read_ready),
        .o_read_busy(read_busy),.i_release_read_buffer(release_read),.i_current_rd_en(rd_en),
        .i_current_rd_addr(rd_addr),.o_current_rd_data(rd_data),.o_current_rd_valid(rd_valid),
        .o_current_valid_bitmap(bitmap),.o_buffer_valid_bits(bank_valid),
        .o_write_buffer_sel(write_sel),.o_read_buffer_sel(read_sel));
    generate if(SERIAL) begin : g_serial_check
        assign process_w=dut.g_serial.u_conv.state_reg==dut.g_serial.u_conv.S_PROCESS_EVENT;
        assign advance_w=dut.g_serial.u_conv.advance_w;
        assign overflow_w=dut.g_serial.u_conv.update_valid_comb &&
            dut.g_serial.u_conv.update_row_sel_comb==2 && dut.g_serial.u_conv.frontier_overflow_comb;
    end else begin : g_fast_check
        assign process_w=dut.g_parallel.u_conv.u_shared_event_controller.state_reg==dut.g_parallel.u_conv.u_shared_event_controller.S_PROCESS_EVENT;
        assign advance_w=dut.g_parallel.u_conv.u_shared_event_controller.advance_w;
        assign overflow_w=dut.g_parallel.u_conv.u_shared_event_controller.frontier_overflow_comb;
        always @(negedge clk) if($test$plusargs("TRACE") && wframe==1 && cycle<100)
            $display("TRACE cycle=%0d state=%0d col=%0d service=%0d retire=%0b valid=%0b addr=%0d ready=%0b advance=%0b",
                     cycle,dut.g_parallel.u_conv.u_shared_event_controller.state_reg,dut.g_parallel.u_conv.u_shared_event_controller.retire_col_reg,
                     dut.g_parallel.u_conv.u_shared_event_controller.retire_service_col_comb,dut.g_parallel.u_conv.u_shared_event_controller.retire_fire_w,
                     dut.conv_valid_w,dut.conv_addr_w,dut.conv_ready_w,advance_w);
    end endgenerate
    wire write_gate=dut.write_busy_w && (!STALL_OUTPUT || cycle%197<110);
    initial begin
        // 只在验证中对已有写回握手施加暂停，不在生产RTL添加测试端口。
        force dut.pool_ready_w=write_gate;
    end
    always @(posedge clk) cycle<=cycle+1;
    `include "check_bank_tasks.vh"
    always @(posedge clk) if(rst_n && counting) begin
        frame_cycles=frame_cycles+1;
        if(!conv_finished) conv_cycles=conv_cycles+1;
        if(prev_stall && (!dut.conv_valid_w || dut.conv_addr_w!==held_addr || dut.conv_data_w!==held_data))
            $fatal(1,"PE output changed while stalled");
        prev_stall=dut.conv_valid_w&&!dut.conv_ready_w;
        held_addr=dut.conv_addr_w; held_data=dut.conv_data_w;
        if(prev_stall) input_stalls=input_stalls+1;
        if(dut.pool_valid_w&&!dut.pool_ready_w) output_stalls=output_stalls+1;
        if(process_w && advance_w) begin
            process_count=process_count+1;
            if(overflow_w) $fatal(1,"frontier overflow");
        end
        if(dut.conv_valid_w&&dut.conv_ready_w) begin
            if(conv_seen[dut.conv_addr_w] || $signed({1'b0,dut.conv_addr_w})<=last_conv_addr)
                $fatal(1,"duplicate/unordered conv frame=%0d addr=%0d",wframe,dut.conv_addr_w);
            conv_seen[dut.conv_addr_w]=1; last_conv_addr=dut.conv_addr_w; conv_packets=conv_packets+1;
            for(ch=0;ch<4;ch=ch+1)
                actual_conv[ch*1024+dut.conv_addr_w]=$signed(dut.conv_data_w[(3-ch)*26 +:26]);
        end
        if(dut.conv_done_w) begin
            conv_finished=1;
            if(process_count!=event_count*(SERIAL?9:1)) $fatal(1,"event processing regression");
            for(index=0;index<4096;index=index+1)
                if(actual_conv[index]!==golden_conv[wframe*4096+index])
                    $fatal(1,"conv frame=%0d index=%0d expected=%0d actual=%0d",
                           wframe,index,golden_conv[wframe*4096+index],actual_conv[index]);
        end
        if(dut.pool_valid_w&&dut.pool_ready_w) begin
            for(ch=0;ch<4;ch=ch+1) begin
                index=ch*256+dut.pool_addr_w;
                if(dut.pool_write_mask_w[ch]) begin
                    if(pool_seen[index] || golden_pool[wframe*1024+index]==0 ||
                       $signed(dut.pool_data_w[(3-ch)*26 +:26])!==golden_pool[wframe*1024+index])
                        $fatal(1,"pool chain frame=%0d index=%0d",wframe,index);
                    pool_seen[index]=1; frame_writes=frame_writes+1;
                end else if(golden_pool[wframe*1024+index]!=0) $fatal(1,"channel write missing");
            end
        end
        if(frame_written) begin
            if(!conv_finished || !bank_valid[write_sel]) $fatal(1,"frame completion before bank valid");
            for(index=0;index<1024;index=index+1)
                if(pool_seen[index] !== (golden_pool[wframe*1024+index]!=0))
                    $fatal(1,"pool incomplete frame=%0d index=%0d",wframe,index);
            total_cycles=total_cycles+frame_cycles; total_conv_cycles=total_conv_cycles+conv_cycles;
            total_writes=total_writes+frame_writes;
            $display("FRAME_PASS id=%0d cycles=%0d conv_cycles=%0d conv_packets=%0d writes=%0d",
                     wframe,frame_cycles,conv_cycles,conv_packets,frame_writes);
        end
    end
    initial begin
        if(!$value$plusargs("DATA_DIR=%s",data_dir)) $fatal(1,"DATA_DIR");
        $readmemh({data_dir,"/input_on.mem"},on_vectors); $readmemh({data_dir,"/input_off.mem"},off_vectors);
        $readmemh({data_dir,"/golden_conv.mem"},golden_conv); $readmemh({data_dir,"/golden_pool.mem"},golden_pool);
        repeat(4) @(negedge clk); rst_n=1;
        fork
            begin
                for(wframe=0;wframe<CASE_COUNT;wframe=wframe+1) begin
                    wait(start_ready);
                    @(negedge clk);
                    for(pixel=0;pixel<4096;pixel=pixel+1) actual_conv[pixel]=0;
                    for(pixel=0;pixel<1024;pixel=pixel+1) begin conv_seen[pixel]=0; pool_seen[pixel]=0; end
                    input_on=on_vectors[wframe]; input_off=off_vectors[wframe];
                    event_count=$countones(input_on|input_off);
                    frame_cycles=0;conv_cycles=0;process_count=0;conv_packets=0;frame_writes=0;
                    conv_finished=0;prev_stall=0;last_conv_addr=-1;counting=1;start=1;
                    @(negedge clk);start=0;input_on=~input_on;input_off=~input_off;
                    wait(frame_written); @(posedge clk); @(negedge clk);counting=0;
                end
            end
            begin
                wait(bank_valid==2'b11);
                repeat(12) begin @(posedge clk); if(start_ready) $fatal(1,"full buffers allowed start"); end
                for(rframe=0;rframe<CASE_COUNT;rframe=rframe+1) read_frame(rframe);
            end
        join
        if(input_stalls==0 || (STALL_OUTPUT&&output_stalls==0) || zero_reads==0)
            $fatal(1,"missing pause/zero coverage");
        $display("PASS chain_frames=%0d serial=%0d forced_stalls=%0d cycles=%0d conv_cycles=%0d writes=%0d input_stalls=%0d output_stalls=%0d zero_reads=%0d negative_reads=%0d",
                 CASE_COUNT,SERIAL,STALL_OUTPUT,total_cycles,total_conv_cycles,total_writes,
                 input_stalls,output_stalls,zero_reads,negative_reads);
        for(stat_ch=0;stat_ch<4;stat_ch=stat_ch+1)
            $display("CHANNEL ch=%0d writes=%0d reads=%0d",stat_ch,lane_writes[stat_ch],lane_reads[stat_ch]);
        $finish;
    end
    initial begin #300000000; $fatal(1,"chain timeout wframe=%0d rframe=%0d",wframe,rframe); end
endmodule
