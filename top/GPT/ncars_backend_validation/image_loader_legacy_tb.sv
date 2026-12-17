`timescale 1ns/1ps
module image_loader_legacy_tb;
    reg clk=0;
    always #5 clk=~clk;
    reg rst_n=0,start=0;
    wire [6:0] addr;
    wire ena,busy,done;
    wire [783:0][7:0] image;
    wire [6271:0] flat_image=image;
    reg [63:0] pipe0,dout;
    integer run_idx,word_idx;
    function [63:0] word_at(input integer index);
        word_at=64'h0123456789abcdef ^ (index*64'h0101010101010101);
    endfunction
    // 故意不连接新base端口，验证旧的整幅读取实例仍从0开始。
    image_loader dut(.clk(clk),.rst_n(rst_n),.i_load_image_start(start),
        .i_bram_dout_raw(dout),.o_bram_addr(addr),.o_bram_ena(ena),
        .o_image_buffer_out(image),.o_loading_busy(busy),.o_load_done(done));
    always @(posedge clk) begin
        if(ena) pipe0<=word_at(addr);
        dout<=pipe0;
    end
    initial begin
        repeat(3) @(negedge clk);rst_n=1;
        for(run_idx=0;run_idx<2;run_idx=run_idx+1) begin
            @(negedge clk);start=1;
            @(negedge clk);start=0;
            wait(done);@(negedge clk);
            for(word_idx=0;word_idx<98;word_idx=word_idx+1)
                if(flat_image[6271-word_idx*64-:64]!==word_at(word_idx))
                    $fatal(1,"legacy loader word=%0d",word_idx);
        end
        $display("PASS legacy_loader_loads=2 words=196 pixels=1568");$finish;
    end
    initial begin #100000;$fatal(1,"legacy loader timeout");end
endmodule
