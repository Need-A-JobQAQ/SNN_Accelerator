`timescale 1ns/1ps
module conv_modular_equivalence_tb;
    parameter READY_PROFILE=0;
    `include "ncars_onoff_vectors.vh"
    reg clk=0; always #5 clk=~clk;
    reg rst_n=0,start=0;
    reg [1023:0] input_on=0,input_off=0;
    reg ready=1;
    wire golden_valid,new_valid,golden_active,new_active,golden_done,new_done;
    wire [9:0] golden_addr,new_addr;
    wire [103:0] golden_data,new_data;
    wire [127:0] golden_stats,new_stats;
    reg [1023:0] on_vectors[0:CASE_COUNT-1],off_vectors[0:CASE_COUNT-1];
    reg signed [25:0] golden_map[0:CASE_COUNT*4096-1];
    reg expected_active[0:CASE_COUNT*1024-1];
    reg signed [25:0] actual_map[0:4095];
    reg seen[0:1023];
    reg counting=0;
    integer case_id=0,pixel=0,ch=0,frame_cycles=0,total_cycles=0,packets=0,total_packets=0;
    integer stalls=0,checked_cycles=0,scan_accepts=0,retire_steps=0;
    integer process_steps=0,expected_events=0;
    integer done_while_stalled=0,before_steps=0,after_steps=0;
    reg done_seen=0,prev_stall=0;
    reg [113:0] held_packet;
    reg [31:0] rng=32'h5a0f1234;
    reg checked_update;
    integer ready_cycle=0;
    string data_dir;
    event_driven_conv_pe_onoff_4ch #(
        .P_KERNEL_ON_WEIGHTS_PACKED(WEIGHTS_ON),.P_KERNEL_OFF_WEIGHTS_PACKED(WEIGHTS_OFF)
    ) golden (
        .clk(clk),.rst_n(rst_n),.i_start(start),.i_input_spike_vector_on(input_on),
        .i_input_spike_vector_off(input_off),.i_current_ready(ready),
        .o_current_valid(golden_valid),.o_current_addr(golden_addr),.o_current_data(golden_data),
        .o_current_active(golden_active),.o_done(golden_done),
        .o_total_retired_pixels(golden_stats[127:96]),.o_total_current_ram_writes(golden_stats[95:64]),
        .o_skipped_clean_retirements(golden_stats[63:32]),.o_priority_search_count(golden_stats[31:0]));
    event_driven_conv_top #(
        .P_KERNEL_ON_WEIGHTS_PACKED(WEIGHTS_ON),.P_KERNEL_OFF_WEIGHTS_PACKED(WEIGHTS_OFF)
    ) dut (
        .clk(clk),.rst_n(rst_n),.i_start(start),.i_input_spike_vector_on(input_on),
        .i_input_spike_vector_off(input_off),.i_current_ready(ready),
        .o_current_valid(new_valid),.o_current_addr(new_addr),.o_current_data(new_data),
        .o_current_active(new_active),.o_done(new_done),
        .o_total_retired_pixels(new_stats[127:96]),.o_total_current_ram_writes(new_stats[95:64]),
        .o_skipped_clean_retirements(new_stats[63:32]),.o_priority_search_count(new_stats[31:0]));

    // 非阻塞赋值生效后比较，连valid=0时保持的地址/数据也要求一致。
    `define CHECK_CTRL(signal) \
        if(dut.u_shared_event_controller.signal !== golden.signal) \
            $fatal(1,"control mismatch case=%0d signal=%s",case_id,`"signal`");
    integer ctrl_idx;
    always @(negedge clk) begin
        #1;
        if(rst_n) begin
        if({golden_valid,golden_addr,golden_data,golden_active,golden_done,golden_stats} !==
           {new_valid,new_addr,new_data,new_active,new_done,new_stats})
            $fatal(1,"output cycle mismatch case=%0d frame_cycle=%0d",case_id,frame_cycles);
        `CHECK_CTRL(state_reg)
        `CHECK_CTRL(state_next)
        `CHECK_CTRL(advance_w)
        `CHECK_CTRL(scanner_start_reg)
        `CHECK_CTRL(scanner_done_seen_reg)
        `CHECK_CTRL(scanner_event_valid_w)
        `CHECK_CTRL(scanner_event_ready_w)
        `CHECK_CTRL(scanner_event_addr_w)
        `CHECK_CTRL(scanner_done_w)
        `CHECK_CTRL(event_accept_w)
        `CHECK_CTRL(active_row_valid_reg)
        `CHECK_CTRL(active_event_row_reg)
        `CHECK_CTRL(pending_event_valid_reg)
        `CHECK_CTRL(event_row_reg)
        `CHECK_CTRL(event_col_reg)
        `CHECK_CTRL(event_polarity_reg)
        `CHECK_CTRL(retire_col_reg)
        `CHECK_CTRL(retire_done_reg)
        `CHECK_CTRL(mixed_buf_idx_reg)
        `CHECK_CTRL(middle_buf_idx_reg)
        `CHECK_CTRL(mixed_dirty_bitmap_comb)
        `CHECK_CTRL(retire_before_needed_w)
        `CHECK_CTRL(retire_after_needed_w)
        `CHECK_CTRL(retire_fire_w)
        `CHECK_CTRL(retire_limit_col_comb)
        `CHECK_CTRL(retire_service_col_comb)
        `CHECK_CTRL(retire_next_col_comb)
        `CHECK_CTRL(retire_service_dirty_comb)
        `CHECK_CTRL(retire_range_done_comb)
        `CHECK_CTRL(frontier_update_valid_0_comb)
        `CHECK_CTRL(frontier_update_valid_1_comb)
        `CHECK_CTRL(frontier_update_valid_2_comb)
        `CHECK_CTRL(frontier_update_idx_0_comb)
        `CHECK_CTRL(frontier_update_idx_1_comb)
        `CHECK_CTRL(frontier_update_idx_2_comb)
        `CHECK_CTRL(frontier_overflow_comb)
        for(ctrl_idx=0;ctrl_idx<32;ctrl_idx=ctrl_idx+1) begin
            if(dut.u_shared_event_controller.buf0_active_reg[ctrl_idx]!==golden.buf0_active_reg[ctrl_idx] ||
               dut.u_shared_event_controller.buf1_active_reg[ctrl_idx]!==golden.buf1_active_reg[ctrl_idx])
                $fatal(1,"dirty metadata mismatch");
        end
        for(ctrl_idx=0;ctrl_idx<3;ctrl_idx=ctrl_idx+1) begin
            if(dut.u_shared_event_controller.frontier_valid_reg[ctrl_idx]!==golden.frontier_valid_reg[ctrl_idx] ||
               dut.u_shared_event_controller.frontier_active_reg[ctrl_idx]!==golden.frontier_active_reg[ctrl_idx])
                $fatal(1,"frontier metadata mismatch");
        end
        checked_cycles=checked_cycles+1;
        end
    end
    `undef CHECK_CTRL

    genvar lane;
    generate for(lane=0;lane<4;lane=lane+1) begin : g_compare_data
        integer index;
        always @(negedge clk) if(rst_n) begin
            if(dut.g_channel_pe[lane].u_pe.o_current_data !== $signed(golden_data[(3-lane)*26 +:26]))
                $fatal(1,"channel output mismatch case=%0d lane=%0d",case_id,lane);
            if(checked_update) begin
            for(index=0;index<32;index=index+1)
                if(dut.g_channel_pe[lane].u_pe.buf0_data_reg[index]!==golden.buf0_data_reg[lane][index] ||
                   dut.g_channel_pe[lane].u_pe.buf1_data_reg[index]!==golden.buf1_data_reg[lane][index])
                    $fatal(1,"buffer mismatch case=%0d lane=%0d col=%0d",case_id,lane,index);
            for(index=0;index<3;index=index+1)
                if(dut.g_channel_pe[lane].u_pe.frontier_data_reg[index]!==golden.frontier_data_reg[lane][index])
                    $fatal(1,"frontier data mismatch case=%0d lane=%0d",case_id,lane);
            end
        end
    end endgenerate

    // 在反压期间也让ready按固定规则变化，不以DUT输出valid生成ready。
    always @(negedge clk) begin
        if(rst_n) begin
            rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
            ready_cycle=ready_cycle+1;
            if(READY_PROFILE==0) ready=1;
            else ready=(ready_cycle%257<151) && (rng[2:0]!=0);
        end
    end
    always @(posedge clk) begin
        checked_update <= golden.advance_w && (start || golden.state_reg==golden.S_PROCESS_EVENT ||
                          golden.retire_fire_w || (golden.state_reg==golden.S_FINISH_ROW&&!golden.finish_needed_w));
        if(rst_n && counting) begin
            frame_cycles=frame_cycles+1;
            if(prev_stall && (!new_valid || {new_addr,new_data}!==held_packet)) $fatal(1,"stall stability");
            prev_stall=new_valid&&!ready;
            held_packet={new_addr,new_data};
            if(prev_stall) stalls=stalls+1;
            if(golden.event_accept_w) scan_accepts=scan_accepts+1;
            if(golden.scanner_done_w&&!golden.advance_w) done_while_stalled=done_while_stalled+1;
            if(golden.advance_w&&golden.state_reg==golden.S_RETIRE_BEFORE) before_steps=before_steps+1;
            if(golden.advance_w&&golden.state_reg==golden.S_RETIRE_AFTER) after_steps=after_steps+1;
            if(golden.advance_w && golden.retire_fire_w) retire_steps=retire_steps+1;
            if(golden.advance_w && golden.state_reg==golden.S_PROCESS_EVENT) process_steps=process_steps+1;
            if(new_valid&&ready) begin
                if(seen[new_addr]) $fatal(1,"duplicate output");
                seen[new_addr]=1; packets=packets+1;
                for(ch=0;ch<4;ch=ch+1) actual_map[ch*1024+new_addr]=$signed(new_data[(3-ch)*26 +:26]);
            end
            if(new_done) done_seen=1;
        end
    end
    initial begin
        if(!$value$plusargs("DATA_DIR=%s",data_dir)) $fatal(1,"DATA_DIR");
        $readmemh({data_dir,"/input_on.mem"},on_vectors);$readmemh({data_dir,"/input_off.mem"},off_vectors);
        $readmemh({data_dir,"/golden.mem"},golden_map);$readmemh({data_dir,"/active.mem"},expected_active);
        repeat(4) @(posedge clk); #1;rst_n=1;
        for(case_id=0;case_id<CASE_COUNT;case_id=case_id+1) begin
            @(posedge clk);#1;
            for(pixel=0;pixel<4096;pixel=pixel+1) actual_map[pixel]=0;
            for(pixel=0;pixel<1024;pixel=pixel+1) seen[pixel]=0;
            input_on=on_vectors[case_id];input_off=off_vectors[case_id];
            expected_events=$countones(input_on|input_off);process_steps=0;
            packets=0;frame_cycles=0;done_seen=0;prev_stall=0;counting=1;start=1;
            @(posedge clk);#1;start=0;input_on=~input_on;input_off=~input_off;
            wait(done_seen);#1;counting=0;
            if(process_steps!=expected_events) $fatal(1,"event count");
            for(pixel=0;pixel<4096;pixel=pixel+1)
                if(actual_map[pixel]!==golden_map[case_id*4096+pixel]) $fatal(1,"PyTorch map case=%0d index=%0d",case_id,pixel);
            for(pixel=0;pixel<1024;pixel=pixel+1)
                if(seen[pixel]!==expected_active[case_id*1024+pixel]) $fatal(1,"active map");
            total_cycles=total_cycles+frame_cycles;total_packets=total_packets+packets;
            $display("CASE_PASS id=%0d cycles=%0d packets=%0d events=%0d",case_id,frame_cycles,packets,expected_events);
        end
        if(READY_PROFILE!=0 && (stalls==0||done_while_stalled==0)) $fatal(1,"no pause/done capture coverage");
        if(before_steps==0||after_steps==0) $fatal(1,"missing retire phase coverage");
        $display("PASS cases=%0d profile=%0d cycles=%0d packets=%0d checked_cycles=%0d stalls=%0d scan_accepts=%0d retire_steps=%0d done_while_stalled=%0d before_steps=%0d after_steps=%0d",
                 CASE_COUNT,READY_PROFILE,total_cycles,total_packets,checked_cycles,stalls,scan_accepts,retire_steps,
                 done_while_stalled,before_steps,after_steps);
        $finish;
    end
    initial begin #100000000; $fatal(1,"timeout case=%0d",case_id);end
endmodule
