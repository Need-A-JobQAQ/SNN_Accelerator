module ncars_snn_top (
    input wire clk,rst_n,i_sample_start,
    input wire i_step_valid,
    input wire [1023:0] i_spikes_on,i_spikes_off,
    output wire o_step_ready,o_sample_ready,o_step_done,
    output wire o_prediction_valid,o_predicted_label,
    output wire [3:0] o_max_spike_count
);
    wire frontend_ready,read_ready,read_busy,read_start,release_buffer;
    wire [1023:0] bitmap;
    wire [103:0] data;
    wire [3:0] rd_valid,rd_en;
    wire [31:0] rd_addr;
    reg [3:0] accepted_steps;
    reg sample_finished_reg;
    wire backend_sample_ready;
    assign o_step_ready=frontend_ready&&(accepted_steps<10)&&!i_sample_start;
    assign o_sample_ready=backend_sample_ready&&((accepted_steps==0)||sample_finished_reg);
    ncars_conv_maxpool_current u_frontend (
        .clk(clk),.rst_n(rst_n),.i_flush(i_sample_start),
        .i_start(i_step_valid&&o_step_ready),.o_start_ready(frontend_ready),
        .i_input_spike_vector_on(i_spikes_on),.i_input_spike_vector_off(i_spikes_off),
        .i_read_start(read_start),.o_read_ready(read_ready),.o_read_busy(read_busy),
        .i_release_read_buffer(release_buffer),.i_current_rd_en(rd_en),.i_current_rd_addr(rd_addr),
        .o_current_rd_data(data),.o_current_rd_valid(rd_valid),.o_current_valid_bitmap(bitmap)
    );
    ncars_backend u_backend (
        .clk(clk),.rst_n(rst_n),.i_sample_start(i_sample_start),
        .i_read_ready(read_ready),.i_read_busy(read_busy),.o_read_start(read_start),
        .o_release_read_buffer(release_buffer),.i_current_bitmap(bitmap),
        .i_current_data(data),.i_current_valid(rd_valid),.o_current_en(rd_en),.o_current_addr(rd_addr),
        .o_sample_ready(backend_sample_ready),.o_step_done(o_step_done),
        .o_prediction_valid(o_prediction_valid),.o_predicted_label(o_predicted_label),
        .o_max_spike_count(o_max_spike_count)
    );
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin accepted_steps<=0;sample_finished_reg<=0;end
        else if(i_sample_start) begin accepted_steps<=0;sample_finished_reg<=0;end
        else begin
            if(i_step_valid&&o_step_ready) accepted_steps<=accepted_steps+1'b1;
            if(o_prediction_valid) sample_finished_reg<=1;
        end
    end
endmodule
