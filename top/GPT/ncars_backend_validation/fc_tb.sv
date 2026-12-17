`timescale 1ns/1ps
module fc_tb;
    `include "fc_cases.vh"
    reg clk=0;always #5 clk=~clk;
    reg rst_n=0,start=0,valid=0,done=0;
    reg [4:0] id=0;
    reg [31:0] mask=0;
    wire ready,out_valid;
    wire [51:0] currents;
    reg [1023:0] inputs[0:FC_CASES-1];
    reg signed [25:0] golden[0:FC_CASES*2-1];
    integer k,b,j;
    block_aer_linear_layer #(.P_NUM_INPUT_EVENTS(1024),.P_NUM_OUTPUT_NEURONS(2),.P_USE_NCARS_WEIGHTS(1)) dut(
        .clk(clk),.rst_n(rst_n),.i_start(start),.i_block_valid(valid),.i_block_id(id),.i_block_mask(mask),
        .i_block_frame_done(done),.o_block_ready(ready),.o_all_currents_I(currents),.o_all_currents_valid(out_valid));
    initial begin
        $dumpfile("fc.vcd");$dumpvars(1,fc_tb);
        $readmemh("fc_inputs.mem",inputs);$readmemh("fc_golden.mem",golden);
        repeat(4) @(negedge clk);rst_n=1;
        for(k=0;k<FC_CASES;k=k+1) begin
            @(negedge clk);start=1;@(negedge clk);start=0;
            for(b=0;b<32;b=b+1) begin
                mask=0;for(j=0;j<32;j=j+1) mask[j]=inputs[k][1023-b*32-j];
                if(mask!=0) begin
                    id=b;valid=1;@(posedge clk);while(!ready) @(posedge clk);
                    @(negedge clk);valid=0;
                    if(b%3==0) repeat(2) @(negedge clk);
                end
            end
            done=1;@(posedge clk);while(!ready) @(posedge clk);
            @(negedge clk);done=0;wait(out_valid);#1;
            if($signed(currents[25:0])!==golden[k*2] || $signed(currents[51:26])!==golden[k*2+1])
                $fatal(1,"FC case=%0d got=%0d,%0d expected=%0d,%0d",k,$signed(currents[25:0]),$signed(currents[51:26]),golden[k*2],golden[k*2+1]);
            @(negedge clk);
        end
        $display("PASS fc_cases=%0d",FC_CASES);$finish;
    end
    initial begin #10000000;$fatal(1,"FC timeout");end
endmodule
