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
    wire [3:0] current_step=dut.cu_current_time_step_t;
    wire [31:0] frame_index=sample*10+current_step;
    snn_top dut(.clk(clk), .rst_n(rst_n),
        .i_start_new_image_processing(sample_start), .o_predicted_label(pred_label));
    assign pred_valid=dut.output_prediction_valid;
    assign step_done=dut.lif_spikes_valid;
    assign max_count=dut.output_max_spike_count;
    assign sample_ready=!dut.cu_snn_core_busy;
    wire [51:0] flat_fc_currents_w=dut.neuron_currents;
    integer accepted_steps=0,loads=0,starts=0,overlap=0,requests=0;
    reg [1023:0] locked_on,locked_off;
    always @(posedge clk) begin
        if(sample_start) requests=0;
        else if(rst_n && dut.img_loader_bram_ena) begin
            if(dut.img_loader_bram_addr!==requests[8:0] || requests>=320)
                $fatal(1,"ROM address sequence got=%0d expected=%0d",dut.img_loader_bram_addr,requests);
            requests=requests+1;
        end
    end
    `ifdef INPUT_DELAY
    initial begin
        wait(accepted_steps==41); @(negedge clk);
        force dut.input_load_start_reg=0;
        repeat(2000) @(negedge clk);
        if(!dut.frontend_issue_pending_reg) $fatal(1,"missing pending issue permission");
        release dut.input_load_start_reg;
        dut.input_load_start_reg=1;
        @(negedge clk);dut.input_load_start_reg=0;
        $display("DELAY_PASS pending permission survived delayed input");
    end
    `endif
    always @(posedge clk) if(rst_n&&!sample_start) begin
        if(dut.sample_run_start_w) starts=starts+1;
        if(dut.img_loader_load_done) loads=loads+1;
        if(dut.conv_layer_actual_start_r) begin
            if(dut.loaded_image_bits_w[2047:1024]!==on_mem[sample*10+accepted_steps%10] ||
               dut.loaded_image_bits_w[1023:0]!==off_mem[sample*10+accepted_steps%10])
                $fatal(1,"input ordering sample=%0d accepted=%0d",sample,accepted_steps);
            accepted_cycle[sample*10+accepted_steps%10]=cycle;
            locked_on=dut.loaded_image_bits_w[2047:1024];
            locked_off=dut.loaded_image_bits_w[1023:0];
            accepted_steps=accepted_steps+1;
        end
        if(dut.conv_layer_busy_r && !dut.conv_layer_actual_start_r &&
           (dut.g_onoff_frontend.u_conv.u_shared_event_controller.input_on_reg!==locked_on ||
            dut.g_onoff_frontend.u_conv.u_shared_event_controller.input_off_reg!==locked_off))
            $fatal(1,"locked input overwritten");
        if(dut.img_loader_loading_busy && dut.conv_layer_busy_r) overlap=overlap+1;
        if(dut.fifo_overflow || dut.block_fifo_overflow) $fatal(1,"system FIFO overflow aer=%b block=%b",dut.fifo_overflow,dut.block_fifo_overflow);
    end

    always @(posedge clk) cycle<=cycle+1;
    genvar c;
    generate for(c=0;c<4;c=c+1) begin : g_check
        `define CORE dut.gen_multicore_conv_lif.u_conv_lif_sparse_multicore.gen_sparse_cores[c].u_sparse_core
        always @(posedge clk) if(rst_n&&!sample_start) begin
            if(dut.conv_lif_actual_enable_r) begin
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
            if(dut.conv_lif_spikes_valid) begin
                if(`CORE.active_state_bitmap_reg!==expected_active[frame_index][c*256+:256]) $fatal(1,"active bitmap");
                for(integer a=0;a<256;a=a+1)
                    if(`CORE.u_membrane_potential_ram.ram_mem[a]!==hidden_mem[frame_index*1024+c*256+a])
                        $fatal(1,"hidden RAM sample=%0d step=%0d ch=%0d addr=%0d",sample,current_step,c,a);
            end
        end
        `undef CORE
    end endgenerate
    always @(posedge clk) if(rst_n&&!sample_start) begin
        if(dut.conv_lif_core_fifo_overflow) $fatal(1,"hidden FIFO overflow");
        if(dut.conv_lif_spikes_valid) begin
            if(dut.conv_lif_output_spikes!==expected_hidden[frame_index]) $fatal(1,"hidden spikes");
            hidden_checks=hidden_checks+1024;
        end
        if(dut.neuron_currents_valid) begin
            for(integer c=0;c<2;c=c+1)
                if($signed(flat_fc_currents_w[c*26+:26])!==fc_mem[frame_index*2+c])
                    $fatal(1,"FC sample=%0d step=%0d ch=%0d got=%0d expected=%0d",sample,current_step,c,$signed(flat_fc_currents_w[c*26+:26]),fc_mem[frame_index*2+c]);
        end
        if(step_done) begin
            if(dut.lif_output_spikes!==out_spikes[frame_index]) $fatal(1,"output spikes");
            if(dut.u_lif_neuron_layer.gen_lif_cells_in_layer[0].u_lif_cell_inst.membrane_potential_v_reg!==out_mem[frame_index*2]) $fatal(1,"output membrane0");
            if(dut.u_lif_neuron_layer.gen_lif_cells_in_layer[1].u_lif_cell_inst.membrane_potential_v_reg!==out_mem[frame_index*2+1]) $fatal(1,"output membrane1");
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
            wait(sample_ready);@(negedge clk);
            for(t=0;t<10;t=t+1) begin
                for(integer w=0;w<16;w=w+1) begin
                    dut.u_image_bram.mem[t*32+w]=on_mem[sample*10+t] >> ((15-w)*64);
                    dut.u_image_bram.mem[t*32+16+w]=off_mem[sample*10+t] >> ((15-w)*64);
                end
            end
            sample_start=1;
            @(negedge clk);sample_start=0;
            wait(pred_valid);#1;
            if(pred_label!==predictions[sample]) $fatal(1,"prediction sample=%0d",sample);
            if(max_count !== ((class_counts[sample*2]>class_counts[sample*2+1]) ? class_counts[sample*2]:class_counts[sample*2+1])) $fatal(1,"class count");
            if(requests!=320) $fatal(1,"wrong ROM request count");
            if(step_checks!=(sample+1)*10) $fatal(1,"wrong number of steps");
            $display("SAMPLE_PASS id=%0d label=%0d max_count=%0d",sample,pred_label,max_count);
            if(sample==0) $dumpoff;
            @(negedge clk);
        end
        $fclose(fd);
        if(loads!=NSAMPLES*10 || accepted_steps!=NSAMPLES*10 || starts!=NSAMPLES || overlap==0) $fatal(1,"input counts loads=%0d accepted=%0d starts=%0d overlap=%0d",loads,accepted_steps,starts,overlap);
        $display("INPUT_PASS loads=%0d accepted=%0d sample_starts=%0d overlap=%0d",loads,accepted_steps,starts,overlap);
        $display("PASS samples=%0d steps=%0d hidden_values=%0d updates=%0d current_reads=%0d cycles=%0d",NSAMPLES,step_checks,hidden_checks,update_checks,read_checks,cycle);$finish;
    end
    initial begin #100000000;$fatal(1,"network timeout sample=%0d step=%0d state=%0d",sample,current_step,dut.u_control_unit.current_state_reg);end
endmodule

// 本地仿真专用两拍ROM模型；Vivado中使用photo_input IP。
module photo_input(input wire clka,ena,input wire [8:0] addra,output reg [63:0] douta);
    reg [63:0] mem[0:319];
    reg [63:0] pipe0;
    always @(posedge clka) begin
        if(ena) pipe0<=mem[addra];
        douta<=pipe0;
    end
endmodule
