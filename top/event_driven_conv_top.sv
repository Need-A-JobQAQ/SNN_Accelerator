module event_driven_conv_top #(
    parameter P_INPUT_HEIGHT = 32,
    parameter P_INPUT_WIDTH = 32,
    parameter P_NUM_INPUT_PIXELS = 1024,
    parameter P_KERNEL_SIZE = 3,
    parameter P_PADDING = 1,
    parameter P_WEIGHT_BIT_WIDTH = 16,
    parameter P_NEURON_VALUE_TOTAL_BITS = 26,
    parameter P_NUM_OUTPUT_CHANNELS = 4,
    parameter [P_NUM_OUTPUT_CHANNELS*9*P_WEIGHT_BIT_WIDTH-1:0] P_KERNEL_ON_WEIGHTS_PACKED = 0,
    parameter [P_NUM_OUTPUT_CHANNELS*9*P_WEIGHT_BIT_WIDTH-1:0] P_KERNEL_OFF_WEIGHTS_PACKED = 0
) (
    input wire clk, rst_n, i_start,
    input wire [P_NUM_INPUT_PIXELS-1:0] i_input_spike_vector_on,
    input wire [P_NUM_INPUT_PIXELS-1:0] i_input_spike_vector_off,
    input wire i_current_ready,
    output wire o_current_valid,
    output wire [$clog2(P_NUM_INPUT_PIXELS)-1:0] o_current_addr,
    output wire [P_NUM_OUTPUT_CHANNELS*P_NEURON_VALUE_TOTAL_BITS-1:0] o_current_data,
    output wire o_current_active,
    output wire o_done,
    output wire [31:0] o_total_retired_pixels,
    output wire [31:0] o_total_current_ram_writes,
    output wire [31:0] o_skipped_clean_retirements,
    output wire [31:0] o_priority_search_count
);
    localparam LP_COL_WIDTH = $clog2(P_INPUT_WIDTH);
    wire advance_w, clear_frame_w, process_event_w, retire_w, finish_row_w, release_w;
    wire mixed_buf0_w, middle_buf0_w;
    wire [LP_COL_WIDTH-1:0] retire_col_w;
    wire [1:0] event_polarity_w;
    wire [3*LP_COL_WIDTH-1:0] update_col_w;
    wire [2:0] update_old_valid_w, update_mid_valid_w, update_new_valid_w;
    wire [2:0] new_to_buffer_w, frontier_update_valid_w, frontier_valid_w;
    wire [5:0] frontier_update_idx_w;

    shared_event_controller #(
        .P_INPUT_HEIGHT(P_INPUT_HEIGHT), .P_INPUT_WIDTH(P_INPUT_WIDTH),
        .P_NUM_INPUT_PIXELS(P_NUM_INPUT_PIXELS), .P_KERNEL_SIZE(P_KERNEL_SIZE), .P_PADDING(P_PADDING)
    ) u_shared_event_controller (
        .clk(clk), .rst_n(rst_n), .i_start(i_start),
        .i_input_spike_vector_on(i_input_spike_vector_on), .i_input_spike_vector_off(i_input_spike_vector_off),
        .i_current_ready(i_current_ready), .o_current_valid(o_current_valid), .o_current_addr(o_current_addr),
        .o_current_active(o_current_active), .o_done(o_done),
        .o_total_retired_pixels(o_total_retired_pixels), .o_total_current_ram_writes(o_total_current_ram_writes),
        .o_skipped_clean_retirements(o_skipped_clean_retirements), .o_priority_search_count(o_priority_search_count),
        .o_advance(advance_w), .o_clear_frame(clear_frame_w), .o_process_event(process_event_w),
        .o_retire(retire_w), .o_finish_row(finish_row_w), .o_release(release_w),
        .o_mixed_buf0(mixed_buf0_w), .o_middle_buf0(middle_buf0_w), .o_retire_col(retire_col_w),
        .o_event_polarity(event_polarity_w), .o_update_col(update_col_w),
        .o_update_old_valid(update_old_valid_w), .o_update_mid_valid(update_mid_valid_w),
        .o_update_new_valid(update_new_valid_w), .o_new_to_buffer(new_to_buffer_w),
        .o_frontier_update_valid(frontier_update_valid_w), .o_frontier_update_idx(frontier_update_idx_w),
        .o_frontier_valid(frontier_valid_w)
    );

    genvar channel_idx;
    generate for (channel_idx=0; channel_idx<P_NUM_OUTPUT_CHANNELS; channel_idx=channel_idx+1) begin : g_channel_pe
        conv_channel_pe #(
            .P_INPUT_WIDTH(P_INPUT_WIDTH), .P_WEIGHT_BIT_WIDTH(P_WEIGHT_BIT_WIDTH),
            .P_NEURON_VALUE_TOTAL_BITS(P_NEURON_VALUE_TOTAL_BITS),
            .P_KERNEL_ON_WEIGHTS_PACKED(P_KERNEL_ON_WEIGHTS_PACKED[(P_NUM_OUTPUT_CHANNELS-1-channel_idx)*9*P_WEIGHT_BIT_WIDTH +: 9*P_WEIGHT_BIT_WIDTH]),
            .P_KERNEL_OFF_WEIGHTS_PACKED(P_KERNEL_OFF_WEIGHTS_PACKED[(P_NUM_OUTPUT_CHANNELS-1-channel_idx)*9*P_WEIGHT_BIT_WIDTH +: 9*P_WEIGHT_BIT_WIDTH])
        ) u_pe (
            .clk(clk), .rst_n(rst_n), .i_advance(advance_w), .i_clear_frame(clear_frame_w),
            .i_process_event(process_event_w), .i_retire(retire_w), .i_finish_row(finish_row_w),
            .i_release(release_w), .i_mixed_buf0(mixed_buf0_w), .i_middle_buf0(middle_buf0_w),
            .i_retire_col(retire_col_w), .i_event_polarity(event_polarity_w), .i_update_col(update_col_w),
            .i_update_old_valid(update_old_valid_w), .i_update_mid_valid(update_mid_valid_w),
            .i_update_new_valid(update_new_valid_w), .i_new_to_buffer(new_to_buffer_w),
            .i_frontier_update_valid(frontier_update_valid_w), .i_frontier_update_idx(frontier_update_idx_w),
            .i_frontier_valid(frontier_valid_w),
            .o_current_data(o_current_data[(P_NUM_OUTPUT_CHANNELS-1-channel_idx)*P_NEURON_VALUE_TOTAL_BITS +: P_NEURON_VALUE_TOTAL_BITS])
        );
    end endgenerate
endmodule
