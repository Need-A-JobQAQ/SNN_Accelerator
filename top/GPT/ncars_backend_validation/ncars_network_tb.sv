`timescale 1ns/1ps
module ncars_network_tb;
    `include "cases.vh"
    reg clk=0;always #5 clk=~clk;
    reg rst_n=0,sample_start=0,step_valid=0;
    reg [1023:0] on_bits=0,off_bits=0;
    wire step_ready,sample_ready,step_done,pred_valid,pred_label;
    wire [3:0] max_count;
    reg [1023:0] on_mem[0:NSAMPLES*10-1],off_mem[0:NSAMPLES*10-1];
    reg [1023:0] expected_hidden[0:NSAMPLES*10-1],expected_active[0:NSAMPLES*10-1],expected_updates[0:NSAMPLES*10-1];
    reg signed [25:0] pool[0:NSAMPLES*10240-1],hidden_mem[0:NSAMPLES*10240-1];
    reg signed [25:0] fc_mem[0:NSAMPLES*20-1],out_mem[0:NSAMPLES*20-1];
    reg [1:0] out_spikes[0:NSAMPLES*10-1];
    reg predictions[0:NSAMPLES-1];
    reg [3:0] class_counts[0:NSAMPLES*2-1];
    integer sample=0,t=0,cycle=0,step_checks=0,hidden_checks=0,read_checks=0,update_checks=0;
    integer accepted_cycle[0:NSAMPLES*10-1];
    integer fd;
    wire [3:0] current_step=dut.u_backend.step_reg;
    wire [31:0] frame_index=sample*10+current_step;
    `ifdef NCARS_BACKEND_ONLY
    ncars_backend_fixture dut(.clk(clk),.rst_n(rst_n),.i_sample_start(sample_start),
    `else
    ncars_snn_top dut(.clk(clk),.rst_n(rst_n),.i_sample_start(sample_start),
    `endif
        .i_step_valid(step_valid),.i_spikes_on(on_bits),.i_spikes_off(off_bits),
        .o_step_ready(step_ready),.o_sample_ready(sample_ready),.o_step_done(step_done),
        .o_prediction_valid(pred_valid),.o_predicted_label(pred_label),.o_max_spike_count(max_count));
    always @(posedge clk) cycle<=cycle+1;
    genvar c;
    generate for(c=0;c<4;c=c+1) begin : g_check
        `define CORE dut.u_backend.u_hidden.gen_sparse_cores[c].u_sparse_core
        always @(posedge clk) if(rst_n&&!sample_start) begin
            if(dut.u_backend.hidden_start) begin
                if(`CORE.active_bitmap_start_w!==expected_updates[frame_index][c*256+:256])
                    $fatal(1,"update bitmap sample=%0d step=%0d ch=%0d",sample,current_step,c);
            end
            if(`CORE.lif_membrane_write_en_w && !`CORE.clear_membrane_en_w) begin
                update_checks=update_checks+1;
                if(`CORE.process_has_current_w) read_checks=read_checks+1;
                if(`CORE.process_input_current_w!==pool[frame_index*1024+c*256+`CORE.process_local_addr_w])
                    $fatal(1,"current read sample=%0d step=%0d ch=%0d addr=%0d",sample,current_step,c,`CORE.process_local_addr_w);
                if(`CORE.lif_membrane_write_data_w!==hidden_mem[frame_index*1024+c*256+`CORE.process_local_addr_w])
                    $fatal(1,"LIF update sample=%0d step=%0d ch=%0d",sample,current_step,c);
            end
            if(dut.u_backend.hidden_done) begin
                if(`CORE.active_state_bitmap_reg!==expected_active[frame_index][c*256+:256]) $fatal(1,"active bitmap");
                for(integer a=0;a<256;a=a+1)
                    if(`CORE.u_membrane_potential_ram.ram_mem[a]!==hidden_mem[frame_index*1024+c*256+a])
                        $fatal(1,"hidden RAM sample=%0d step=%0d ch=%0d addr=%0d",sample,current_step,c,a);
            end
        end
        `undef CORE
    end endgenerate
    always @(posedge clk) if(rst_n&&!sample_start) begin
        if(dut.u_backend.fifo_overflow) $fatal(1,"hidden FIFO overflow");
        if(dut.u_backend.hidden_done) begin
            if(dut.u_backend.hidden_spikes!==expected_hidden[frame_index]) $fatal(1,"hidden spikes");
            hidden_checks=hidden_checks+1024;
        end
        if(dut.u_backend.fc_valid) begin
            for(integer c=0;c<2;c=c+1)
                if($signed(dut.u_backend.fc_currents[c*26+:26])!==fc_mem[frame_index*2+c])
                    $fatal(1,"FC sample=%0d step=%0d ch=%0d got=%0d expected=%0d",sample,current_step,c,$signed(dut.u_backend.fc_currents[c*26+:26]),fc_mem[frame_index*2+c]);
        end
        if(step_done) begin
            if(dut.u_backend.output_spikes!==out_spikes[frame_index]) $fatal(1,"output spikes");
            if(dut.u_backend.u_output.gen_lif_cells_in_layer[0].u_lif_cell_inst.membrane_potential_v_reg!==out_mem[frame_index*2]) $fatal(1,"output membrane0");
            if(dut.u_backend.u_output.gen_lif_cells_in_layer[1].u_lif_cell_inst.membrane_potential_v_reg!==out_mem[frame_index*2+1]) $fatal(1,"output membrane1");
            step_checks=step_checks+1;
            $display("STEP_PASS sample=%0d step=%0d latency=%0d",sample,current_step,cycle-accepted_cycle[frame_index]);
            $fdisplay(fd,"%0d,%0d,%0d",sample,current_step,cycle-accepted_cycle[frame_index]);
        end
    end
    initial begin
        `ifdef NCARS_BACKEND_ONLY
        $dumpfile("ncars_backend.vcd");fd=$fopen("backend_cycles.csv","w");
        `else
        $dumpfile("ncars_network.vcd");fd=$fopen("network_cycles.csv","w");
        `endif
        $dumpvars(1,ncars_network_tb);$fdisplay(fd,"sample,step,input_to_output_cycles");
        $readmemh("on.mem",on_mem);$readmemh("off.mem",off_mem);
        $readmemh("hidden_spikes.mem",expected_hidden);$readmemh("active.mem",expected_active);$readmemh("updates.mem",expected_updates);
        $readmemh("pool.mem",pool);$readmemh("hidden_mem.mem",hidden_mem);$readmemh("fc.mem",fc_mem);
        $readmemh("output_mem.mem",out_mem);$readmemh("output_spikes.mem",out_spikes);$readmemh("predictions.mem",predictions);
        $readmemh("class_counts.mem",class_counts);
        repeat(4) @(negedge clk);rst_n=1;
        for(sample=0;sample<NSAMPLES;sample=sample+1) begin
            wait(sample_ready);@(negedge clk);sample_start=1;
            @(negedge clk);sample_start=0;
            for(t=0;t<10;t=t+1) begin
                @(negedge clk);on_bits=on_mem[sample*10+t];off_bits=off_mem[sample*10+t];step_valid=1;
                @(posedge clk);while(!step_ready) @(posedge clk);
                accepted_cycle[sample*10+t]=cycle;
                @(negedge clk);step_valid=0;
            end
            wait(pred_valid);#1;
            if(pred_label!==predictions[sample]) $fatal(1,"prediction sample=%0d",sample);
            if(max_count !== ((class_counts[sample*2]>class_counts[sample*2+1]) ? class_counts[sample*2]:class_counts[sample*2+1])) $fatal(1,"class count");
            if(step_checks!=(sample+1)*10) $fatal(1,"wrong number of steps");
            $display("SAMPLE_PASS id=%0d label=%0d max_count=%0d",sample,pred_label,max_count);
            if(sample==0) $dumpoff;
            @(negedge clk);
        end
        $fclose(fd);
        $display("PASS samples=%0d steps=%0d hidden_values=%0d updates=%0d current_reads=%0d cycles=%0d",NSAMPLES,step_checks,hidden_checks,update_checks,read_checks,cycle);$finish;
    end
    initial begin #100000000;$fatal(1,"network timeout sample=%0d step=%0d state=%0d",sample,current_step,dut.u_backend.state_reg);end
endmodule
