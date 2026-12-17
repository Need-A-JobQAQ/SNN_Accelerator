module ncars_backend #(
    parameter P_DATA_WIDTH=26
) (
    input wire clk,rst_n,i_sample_start,
    input wire i_read_ready,i_read_busy,
    output wire o_read_start,o_release_read_buffer,
    input wire [1023:0] i_current_bitmap,
    input wire [4*P_DATA_WIDTH-1:0] i_current_data,
    input wire [3:0] i_current_valid,
    output wire [3:0] o_current_en,
    output wire [31:0] o_current_addr,
    output wire o_sample_ready,
    output wire o_step_done,o_prediction_valid,o_predicted_label,
    output wire [3:0] o_step_index,
    output wire [3:0] o_max_spike_count
);
    // 新样本复位膜电位；时间步之间只启动计算，不复位状态。
    wire local_rst_n=rst_n&&!i_sample_start;
    localparam S_WAIT=0,S_READ=1,S_RUN=2,S_DECIDE=3,S_DONE=4;
    reg [2:0] state_reg;
    reg [3:0] step_reg;
    wire hidden_ready,hidden_done,hidden_event_valid,hidden_event_done,hidden_event_ready;
    wire [9:0] hidden_event_addr;
    wire [1023:0] hidden_spikes;
    wire fifo_overflow;
    wire block_valid,block_ready,block_done;
    wire [4:0] block_id;
    wire [31:0] block_mask;
    reg block_done_pending_reg;
    wire fc_frame_done=block_done_pending_reg||block_done;
    wire [2*P_DATA_WIDTH-1:0] fc_currents;
    wire fc_valid,output_valid;
    wire [1:0] output_spikes;
    wire hidden_start=(state_reg==S_READ)&&i_read_busy;
    wire decision=(state_reg==S_DECIDE);
    assign o_read_start=(state_reg==S_WAIT)&&hidden_ready&&i_read_ready;
    assign o_release_read_buffer=hidden_done;
    assign o_step_done=output_valid;
    assign o_step_index=step_reg;
    assign o_sample_ready=hidden_ready&&((state_reg==S_WAIT&&step_reg==0)||state_reg==S_DONE);
    conv_lif_sparse_multicore #(
        .P_NUM_NEURONS(1024),.P_CORE_NUM_NEURONS(256),.P_NUM_INPUT_PIXELS(256),
        .P_INPUT_HEIGHT(16),.P_INPUT_WIDTH(16),.P_CURRENT_CHANNELS(4),
        .P_NEURON_VALUE_TOTAL_BITS(P_DATA_WIDTH),.P_V_THRESHOLD_FIXED(1024),
        .P_SKIP_THRESHOLD_SHIFT(5),.P_CORE_EVENT_FIFO_DEPTH(256)
    ) u_hidden (
        .clk(clk),.rst_n(local_rst_n),.i_enable_layer(hidden_start),
        .i_input_spike_vector(256'b0),.i_current_valid_bitmap(i_current_bitmap),
        .i_all_currents_I({1024*P_DATA_WIDTH{1'b0}}),
        .i_current_4ch_data(i_current_data),.i_current_4ch_valid(i_current_valid),
        .o_current_4ch_en(o_current_en),.o_current_4ch_addr(o_current_addr),
        .i_event_ready(hidden_event_ready),.o_all_spikes_out(hidden_spikes),
        .o_all_spikes_valid(hidden_done),.o_layer_ready(hidden_ready),
        .o_event_valid(hidden_event_valid),.o_event_addr(hidden_event_addr),
        .o_event_frame_done(hidden_event_done),.o_core_fifo_overflow(fifo_overflow)
    );
    aer_to_block_mask_packer #(.P_EVENT_ADDR_WIDTH(10),.P_BLOCK_ID_WIDTH(5)) u_packer (
        .clk(clk),.rst_n(local_rst_n),.i_clear(hidden_start),
        .i_event_valid(hidden_event_valid),.i_event_addr(hidden_event_addr),
        .i_event_frame_done(hidden_event_done),.o_event_ready(hidden_event_ready),
        .o_block_valid(block_valid),.o_block_id(block_id),.o_block_mask(block_mask),
        .i_block_ready(block_ready),.o_block_frame_done(block_done)
    );
    block_aer_linear_layer #(
        .P_NUM_INPUT_EVENTS(1024),.P_NUM_OUTPUT_NEURONS(2),.P_USE_NCARS_WEIGHTS(1),
        .P_NEURON_VALUE_TOTAL_BITS(P_DATA_WIDTH)
    ) u_fc (
        .clk(clk),.rst_n(local_rst_n),.i_start(hidden_start),.i_block_valid(block_valid),
        .i_block_id(block_id),.i_block_mask(block_mask),.i_block_frame_done(fc_frame_done),
        .o_block_ready(block_ready),.o_all_currents_I(fc_currents),.o_all_currents_valid(fc_valid)
    );
    // packer的结束脉冲可能到达于FC扫描group期间，保留到FC可接收为止。
    always @(posedge clk or negedge local_rst_n) begin
        if(!local_rst_n) block_done_pending_reg<=0;
        else if(hidden_start || (fc_frame_done&&block_ready)) block_done_pending_reg<=0;
        else if(block_done) block_done_pending_reg<=1;
    end
    lif_neuron_layer #(.P_NUM_OUTPUT_NEURONS(2),.P_NEURON_VALUE_TOTAL_BITS(P_DATA_WIDTH)) u_output (
        .clk(clk),.rst_n(local_rst_n),.i_enable_layer(fc_valid),.i_all_currents_I(fc_currents),
        .o_all_spikes_out(output_spikes),.o_all_spikes_valid(output_valid)
    );
    // 固定10步计数；不使用early_stop输出。平票时原模块保留类别0。
    output_logic #(.P_NUM_OUTPUT_NEURONS(2),.P_T_MAX(10)) u_classifier (
        .clk(clk),.rst_n(local_rst_n),.i_accum_en(output_valid),.i_decision_en(decision),
        .i_current_time_step(step_reg),.i_lif_spike_vector(output_spikes),
        .o_predicted_label(o_predicted_label),.o_prediction_valid(o_prediction_valid),
        .o_max_spike_count(o_max_spike_count)
    );
    always @(posedge clk or negedge local_rst_n) begin
        if(!local_rst_n) begin state_reg<=S_WAIT;step_reg<=0;end
        else case(state_reg)
            S_WAIT: if(o_read_start) state_reg<=S_READ;
            S_READ: if(i_read_busy) state_reg<=S_RUN;
            S_RUN: if(output_valid) begin
                if(step_reg==9) state_reg<=S_DECIDE;
                else begin step_reg<=step_reg+1'b1;state_reg<=S_WAIT;end
            end
            S_DECIDE: state_reg<=S_DONE;
            S_DONE: state_reg<=S_DONE;
            default: state_reg<=S_WAIT;
        endcase
    end
endmodule
