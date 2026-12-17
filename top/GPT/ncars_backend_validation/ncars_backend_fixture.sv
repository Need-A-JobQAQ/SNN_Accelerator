// 仅用于验证：直接将Python池化参考写入真实Current BRAM，不经过卷积和池化。
module ncars_backend_fixture (
    input wire clk,rst_n,i_sample_start,i_step_valid,
    input wire [1023:0] i_spikes_on,i_spikes_off,
    output wire o_step_ready,o_sample_ready,o_step_done,o_prediction_valid,o_predicted_label,
    output wire [3:0] o_max_spike_count
);
    `include "cases.vh"
    reg signed [25:0] pool[0:NSAMPLES*10240-1];
    integer sample=-1,step=0;
    reg [7:0] col=0;
    reg writing=0;
    wire write_ready,write_busy,read_ready,read_busy,read_start,release_buffer;
    wire [1023:0] bitmap;
    wire [103:0] rd_data;
    wire [3:0] rd_en,rd_valid;
    wire [31:0] rd_addr;
    reg [103:0] wr_data;
    reg [3:0] mask;
    wire write_start=i_step_valid&&o_step_ready;
    assign o_step_ready=write_ready&&!writing&&step<10&&!i_sample_start;
    // pool是只读测试向量，显式敏感表避免Icarus将整个大数组展开为敏感项。
    always @(writing or sample or step or col) begin
        mask=0;wr_data=0;
        if(writing) for(integer c=0;c<4;c=c+1) begin
            wr_data[(3-c)*26+:26]=pool[(sample*10+step)*1024+c*256+col];
            mask[c]=pool[(sample*10+step)*1024+c*256+col]!=0;
        end
    end
    conv_current_pingpong_buffer_4ch u_current (
        .clk(clk),.rst_n(rst_n),.i_flush(i_sample_start),.i_write_start(write_start),
        .o_write_ready(write_ready),.o_write_busy(write_busy),.i_current_wr_en(mask),
        .i_current_wr_addr(col),.i_current_wr_data(wr_data),.i_current_wr_done(writing&&col==255),
        .i_read_start(read_start),.o_read_ready(read_ready),.o_read_busy(read_busy),
        .i_release_read_buffer(release_buffer),.i_current_rd_en(rd_en),.i_current_rd_addr(rd_addr),
        .o_current_rd_data(rd_data),.o_current_rd_valid(rd_valid),.o_current_valid_bitmap(bitmap)
    );
    ncars_backend u_backend (
        .clk(clk),.rst_n(rst_n),.i_sample_start(i_sample_start),.i_read_ready(read_ready),.i_read_busy(read_busy),
        .o_read_start(read_start),.o_release_read_buffer(release_buffer),.i_current_bitmap(bitmap),
        .i_current_data(rd_data),.i_current_valid(rd_valid),.o_current_en(rd_en),.o_current_addr(rd_addr),
        .o_sample_ready(o_sample_ready),.o_step_done(o_step_done),.o_prediction_valid(o_prediction_valid),
        .o_predicted_label(o_predicted_label),.o_max_spike_count(o_max_spike_count)
    );
    initial $readmemh("pool.mem",pool);
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin sample<=-1;step<=0;writing<=0;col<=0;end
        else if(i_sample_start) begin sample<=sample+1;step<=0;writing<=0;col<=0;end
        else if(write_start) begin writing<=1;col<=0;end
        else if(writing) begin
            if(col==255) begin writing<=0;col<=0;step<=step+1;end
            else col<=col+1'b1;
        end
    end
endmodule
