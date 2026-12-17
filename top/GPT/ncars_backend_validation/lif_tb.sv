`timescale 1ns/1ps
module lif_tb;
    reg clk=0;always #5 clk=~clk;
    reg rst_n=0,start=0;
    reg [1023:0] bitmap;
    wire [3:0] rd_en;
    wire [31:0] rd_addr;
    reg [103:0] data=0;
    reg [3:0] valid=0;
    wire ready,done,overflow;
    wire [1023:0] spikes;
    reg signed [25:0] currents[0:20479],membrane[0:20479];
    reg [1023:0] active[0:19],goldspikes[0:19],updates[0:19];
    integer sample=0,t=0,frame=0,checked=0;
    integer current_only=0,active_only=0,both=0,neither=0;
    conv_lif_sparse_multicore #(.P_NUM_NEURONS(1024),.P_CORE_NUM_NEURONS(256),.P_NUM_INPUT_PIXELS(256),
        .P_INPUT_HEIGHT(16),.P_INPUT_WIDTH(16),.P_CURRENT_CHANNELS(4),.P_V_THRESHOLD_FIXED(1024),.P_CORE_EVENT_FIFO_DEPTH(256)) dut(
        .clk(clk),.rst_n(rst_n),.i_enable_layer(start),.i_input_spike_vector(256'b0),.i_current_valid_bitmap(bitmap),
        .i_all_currents_I({26624{1'b0}}),.i_current_4ch_data(data),.i_current_4ch_valid(valid),
        .o_current_4ch_en(rd_en),.o_current_4ch_addr(rd_addr),.i_event_ready(1'b1),
        .o_all_spikes_out(spikes),.o_all_spikes_valid(done),.o_layer_ready(ready),.o_core_fifo_overflow(overflow));
    always @(posedge clk) begin
        valid<=rd_en;
        for(integer ch=0;ch<4;ch=ch+1) if(rd_en[ch])
            data[(3-ch)*26+:26]<=currents[frame*1024+ch*256+rd_addr[(3-ch)*8+:8]];
        if(rst_n&&overflow) $fatal(1,"unit LIF FIFO overflow");
    end
    genvar c;
    generate for(c=0;c<4;c=c+1) begin : g_check
        `define CORE dut.gen_sparse_cores[c].u_sparse_core
        always @(posedge clk) if(rst_n&&start) begin
            if(`CORE.active_bitmap_start_w!==updates[frame][c*256+:256]) $fatal(1,"unit update bitmap");
            for(integer a=0;a<256;a=a+1) begin
                if(bitmap[c*256+a]&&`CORE.active_state_bitmap_reg[a]) both=both+1;
                else if(bitmap[c*256+a]) current_only=current_only+1;
                else if(`CORE.active_state_bitmap_reg[a]) active_only=active_only+1;
                else neither=neither+1;
            end
        end
        always @(posedge clk) if(rst_n&&`CORE.lif_membrane_write_en_w&&!`CORE.clear_membrane_en_w) begin
            if(`CORE.process_input_current_w!==currents[frame*1024+c*256+`CORE.process_local_addr_w]) $fatal(1,"unit input current");
            if(`CORE.lif_membrane_write_data_w!==membrane[frame*1024+c*256+`CORE.process_local_addr_w]) $fatal(1,"unit update result");
        end
        `undef CORE
    end endgenerate
    task check_memory;
        for(integer a=0;a<256;a=a+1) begin
            if(dut.gen_sparse_cores[0].u_sparse_core.u_membrane_potential_ram.ram_mem[a]!==membrane[frame*1024+a]) $fatal(1,"unit membrane0");
            if(dut.gen_sparse_cores[1].u_sparse_core.u_membrane_potential_ram.ram_mem[a]!==membrane[frame*1024+256+a]) $fatal(1,"unit membrane1");
            if(dut.gen_sparse_cores[2].u_sparse_core.u_membrane_potential_ram.ram_mem[a]!==membrane[frame*1024+512+a]) $fatal(1,"unit membrane2");
            if(dut.gen_sparse_cores[3].u_sparse_core.u_membrane_potential_ram.ram_mem[a]!==membrane[frame*1024+768+a]) $fatal(1,"unit membrane3");
        end
    endtask
    initial begin
        $dumpfile("lif.vcd");$dumpvars(1,lif_tb);
        $readmemh("lif_currents.mem",currents);$readmemh("lif_mem.mem",membrane);
        $readmemh("lif_active.mem",active);$readmemh("lif_spikes.mem",goldspikes);$readmemh("lif_updates.mem",updates);
        for(sample=0;sample<2;sample=sample+1) begin
            rst_n=0;repeat(4) @(negedge clk);rst_n=1;wait(ready);
            for(t=0;t<10;t=t+1) begin
                frame=sample*10+t;
                for(integer a=0;a<1024;a=a+1) bitmap[a]=currents[frame*1024+a]!=0;
                @(negedge clk);start=1;@(negedge clk);start=0;wait(done);#1;
                if(spikes!==goldspikes[frame]) $fatal(1,"unit spikes");
                if({dut.gen_sparse_cores[3].u_sparse_core.active_state_bitmap_reg,dut.gen_sparse_cores[2].u_sparse_core.active_state_bitmap_reg,
                    dut.gen_sparse_cores[1].u_sparse_core.active_state_bitmap_reg,dut.gen_sparse_cores[0].u_sparse_core.active_state_bitmap_reg}!==active[frame]) $fatal(1,"unit active");
                check_memory();checked=checked+1024;@(negedge clk);wait(ready);
            end
        end
        if(current_only==0||active_only==0||both==0||neither==0) $fatal(1,"missing bitmap category");
        $display("PASS lif_steps=20 checked=%0d current_only=%0d active_only=%0d both=%0d neither=%0d",checked,current_only,active_only,both,neither);$finish;
    end
    initial begin #10000000;$fatal(1,"LIF timeout");end
endmodule
