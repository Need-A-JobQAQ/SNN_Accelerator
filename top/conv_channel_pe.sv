module conv_channel_pe #(
    parameter P_INPUT_WIDTH = 32,
    parameter P_WEIGHT_BIT_WIDTH = 16,
    parameter P_NEURON_VALUE_TOTAL_BITS = 26,
    parameter [9*P_WEIGHT_BIT_WIDTH-1:0] P_KERNEL_ON_WEIGHTS_PACKED = 0,
    parameter [9*P_WEIGHT_BIT_WIDTH-1:0] P_KERNEL_OFF_WEIGHTS_PACKED = 0
) (
    input wire clk, rst_n,
    input wire i_advance,
    input wire i_clear_frame,
    input wire i_process_event,
    input wire i_retire,
    input wire i_finish_row,
    input wire i_release,
    input wire i_mixed_buf0,
    input wire i_middle_buf0,
    input wire [$clog2(P_INPUT_WIDTH)-1:0] i_retire_col,
    input wire [1:0] i_event_polarity,
    input wire [3*$clog2(P_INPUT_WIDTH)-1:0] i_update_col,
    input wire [2:0] i_update_old_valid,
    input wire [2:0] i_update_mid_valid,
    input wire [2:0] i_update_new_valid,
    input wire [2:0] i_new_to_buffer,
    input wire [2:0] i_frontier_update_valid,
    input wire [5:0] i_frontier_update_idx,
    input wire [2:0] i_frontier_valid,
    output reg signed [P_NEURON_VALUE_TOTAL_BITS-1:0] o_current_data
);
    localparam LP_COL_WIDTH = $clog2(P_INPUT_WIDTH);
    // 本模块只有本通道的数据；没有扫描器、FSM、Dirty或Pending状态。
    reg signed [P_NEURON_VALUE_TOTAL_BITS-1:0] buf0_data_reg [0:P_INPUT_WIDTH-1];
    reg signed [P_NEURON_VALUE_TOTAL_BITS-1:0] buf1_data_reg [0:P_INPUT_WIDTH-1];
    reg signed [P_NEURON_VALUE_TOTAL_BITS-1:0] frontier_data_reg [0:2];
    wire signed [P_NEURON_VALUE_TOTAL_BITS-1:0] weight_w [0:8];

    function automatic signed [P_NEURON_VALUE_TOTAL_BITS-1:0] get_kernel_weight;
        input integer kernel_idx;
        input [1:0] polarity;
        reg signed [P_WEIGHT_BIT_WIDTH-1:0] weight_on, weight_off;
        reg signed [P_NEURON_VALUE_TOTAL_BITS-1:0] on_ext, off_ext;
        begin
            weight_on = P_KERNEL_ON_WEIGHTS_PACKED[(8-kernel_idx)*P_WEIGHT_BIT_WIDTH +: P_WEIGHT_BIT_WIDTH];
            weight_off = P_KERNEL_OFF_WEIGHTS_PACKED[(8-kernel_idx)*P_WEIGHT_BIT_WIDTH +: P_WEIGHT_BIT_WIDTH];
            // 保持原来的先符号扩展、再合并ON/OFF贡献的运算顺序。
            on_ext = {{(P_NEURON_VALUE_TOTAL_BITS-P_WEIGHT_BIT_WIDTH){weight_on[P_WEIGHT_BIT_WIDTH-1]}},weight_on};
            off_ext = {{(P_NEURON_VALUE_TOTAL_BITS-P_WEIGHT_BIT_WIDTH){weight_off[P_WEIGHT_BIT_WIDTH-1]}},weight_off};
            get_kernel_weight = (polarity[0] ? on_ext : {P_NEURON_VALUE_TOTAL_BITS{1'b0}}) +
                                (polarity[1] ? off_ext : {P_NEURON_VALUE_TOTAL_BITS{1'b0}});
        end
    endfunction
    genvar kernel_idx;
    generate for (kernel_idx=0; kernel_idx<9; kernel_idx=kernel_idx+1) begin : g_weights
        assign weight_w[kernel_idx] = get_kernel_weight(kernel_idx,i_event_polarity);
    end endgenerate

    integer reset_idx;
    integer col_idx;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (reset_idx=0; reset_idx<P_INPUT_WIDTH; reset_idx=reset_idx+1) begin
                buf0_data_reg[reset_idx] <= 0;
                buf1_data_reg[reset_idx] <= 0;
            end
            for (reset_idx=0; reset_idx<3; reset_idx=reset_idx+1) frontier_data_reg[reset_idx] <= 0;
        end else if (i_advance) begin
            if (i_clear_frame) begin
                for (reset_idx=0; reset_idx<P_INPUT_WIDTH; reset_idx=reset_idx+1) begin
                    buf0_data_reg[reset_idx] <= 0;
                    buf1_data_reg[reset_idx] <= 0;
                end
                for (reset_idx=0; reset_idx<3; reset_idx=reset_idx+1) frontier_data_reg[reset_idx] <= 0;
            end else begin
                if (i_retire) begin
                    if (i_mixed_buf0) buf0_data_reg[i_retire_col] <= frontier_data_reg[0];
                    else buf1_data_reg[i_retire_col] <= frontier_data_reg[0];
                    frontier_data_reg[0] <= frontier_data_reg[1];
                    frontier_data_reg[1] <= frontier_data_reg[2];
                    frontier_data_reg[2] <= 0;
                end
                if (i_process_event) begin
                    // 三列并行；核的2/1/0行分别更新旧/中/新输出行。
                    for (col_idx=0; col_idx<3; col_idx=col_idx+1) begin
                        if (i_update_old_valid[col_idx]) begin
                            if (i_mixed_buf0)
                                buf0_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] <=
                                    buf0_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] + weight_w[6+col_idx];
                            else
                                buf1_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] <=
                                    buf1_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] + weight_w[6+col_idx];
                        end
                        if (i_update_mid_valid[col_idx]) begin
                            if (i_middle_buf0)
                                buf0_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] <=
                                    buf0_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] + weight_w[3+col_idx];
                            else
                                buf1_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] <=
                                    buf1_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] + weight_w[3+col_idx];
                        end
                        if (i_update_new_valid[col_idx]) begin
                            if (i_new_to_buffer[col_idx]) begin
                                if (i_mixed_buf0)
                                    buf0_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] <=
                                        buf0_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] + weight_w[col_idx];
                                else
                                    buf1_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] <=
                                        buf1_data_reg[i_update_col[col_idx*LP_COL_WIDTH +: LP_COL_WIDTH]] + weight_w[col_idx];
                            end else if (i_frontier_update_valid[col_idx]) begin
                                if (i_frontier_valid[i_frontier_update_idx[col_idx*2 +: 2]])
                                    frontier_data_reg[i_frontier_update_idx[col_idx*2 +: 2]] <=
                                        frontier_data_reg[i_frontier_update_idx[col_idx*2 +: 2]] + weight_w[col_idx];
                                else frontier_data_reg[i_frontier_update_idx[col_idx*2 +: 2]] <= weight_w[col_idx];
                            end
                        end
                    end
                end
                if (i_finish_row) begin
                    for (reset_idx=0; reset_idx<3; reset_idx=reset_idx+1) frontier_data_reg[reset_idx] <= 0;
                end
            end
        end
    end

    // 与原模块同一时钟沿捕获退休前的旧值，不增加输出流水级。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) o_current_data <= 0;
        else if (i_advance && i_release) begin
            if (i_mixed_buf0) o_current_data <= buf0_data_reg[i_retire_col];
            else o_current_data <= buf1_data_reg[i_retire_col];
        end
    end
endmodule
