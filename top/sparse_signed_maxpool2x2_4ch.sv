module sparse_signed_maxpool2x2_4ch #(
    parameter P_DATA_WIDTH = 26
) (
    input wire clk,
    input wire rst_n,
    input wire i_flush,
    input wire i_conv_valid,
    output wire o_conv_ready,
    input wire [9:0] i_conv_addr,
    input wire [4*P_DATA_WIDTH-1:0] i_conv_data,
    input wire i_frame_done,
    output wire o_pool_valid,
    input wire i_pool_ready,
    output wire [7:0] o_pool_addr,
    output reg [4*P_DATA_WIDTH-1:0] o_pool_data,
    output reg [3:0] o_pool_write_mask,
    output reg o_frame_done
);
    // 输入是唯一且递增的正常空间地址；未出现的位置在完成后才补作零。
    // 四通道共用地址、出现标记和优先选择，只分别保存/比较最大值。
    reg pair_valid_reg;
    reg [3:0] pair_row_reg;
    reg [4:0] completed_count_reg;
    reg frame_done_pending_reg;
    reg [15:0] touched_reg;
    reg [3:0] seen_reg [0:15];
    reg signed [P_DATA_WIDTH-1:0] max_reg [0:3][0:15];
    wire [3:0] input_pair_row_w = i_conv_addr[9:6];
    wire [3:0] input_pool_col_w = i_conv_addr[4:1];
    wire [1:0] input_slot_w = {i_conv_addr[5], i_conv_addr[0]};
    reg [4:0] completed_count_comb;
    reg [15:0] eligible_comb;
    reg [3:0] selected_col_comb;
    reg signed [P_DATA_WIDTH-1:0] final_value_comb;
    wire has_candidate_w = |eligible_comb;
    wire conv_accept_w = i_conv_valid && o_conv_ready;
    wire pool_accept_w = o_pool_valid && i_pool_ready;
    wire retire_w = has_candidate_w && (!(|o_pool_write_mask) || pool_accept_w);
    integer priority_idx;
    integer compare_ch;
    integer reset_col;
    integer data_ch;

    always @(*) begin
        completed_count_comb = completed_count_reg;
        if (frame_done_pending_reg && !i_conv_valid) begin
            completed_count_comb = 5'd16;
        end else if (i_conv_valid && pair_valid_reg) begin
            if (input_pair_row_w > pair_row_reg) begin
                completed_count_comb = 5'd16;
            end else if (input_pair_row_w == pair_row_reg && i_conv_addr[5] &&
                         {1'b0,input_pool_col_w} > completed_count_reg) begin
                // 当前像素尚未被接收，只能完成它左侧的窗口。
                completed_count_comb = {1'b0,input_pool_col_w};
            end
        end
        eligible_comb = 16'b0;
        selected_col_comb = 4'd0;
        for (priority_idx = 15; priority_idx >= 0; priority_idx = priority_idx - 1) begin
            if (pair_valid_reg && touched_reg[priority_idx] && priority_idx < completed_count_comb) begin
                eligible_comb[priority_idx] = 1'b1;
                selected_col_comb = priority_idx[3:0];
            end
        end
    end

    always @(*) begin
        o_pool_data = {4*P_DATA_WIDTH{1'b0}};
        o_pool_write_mask = 4'b0;
        final_value_comb = {P_DATA_WIDTH{1'b0}};
        for (compare_ch = 0; compare_ch < 4; compare_ch = compare_ch + 1) begin
            final_value_comb = max_reg[compare_ch][selected_col_comb];
            // 只有缺位置时零才参与比较；四个位置齐全时必须允许负最大值。
            if (seen_reg[selected_col_comb] != 4'b1111 && final_value_comb < 0) begin
                final_value_comb = {P_DATA_WIDTH{1'b0}};
            end
            o_pool_data[(3-compare_ch)*P_DATA_WIDTH +: P_DATA_WIDTH] = final_value_comb;
            o_pool_write_mask[compare_ch] = has_candidate_w && (final_value_comb != 0);
        end
    end

    assign o_pool_valid = has_candidate_w && (|o_pool_write_mask) && !i_flush;
    assign o_pool_addr = {pair_row_reg,selected_col_comb};
    assign o_conv_ready = !has_candidate_w && !i_flush &&
                          (!pair_valid_reg || !i_conv_valid || input_pair_row_w == pair_row_reg ||
                           (input_pair_row_w > pair_row_reg && touched_reg == 0));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pair_valid_reg <= 1'b0;
            pair_row_reg <= 4'd0;
            completed_count_reg <= 5'd0;
            frame_done_pending_reg <= 1'b0;
            touched_reg <= 16'b0;
            o_frame_done <= 1'b0;
            for (reset_col = 0; reset_col < 16; reset_col = reset_col + 1) begin
                seen_reg[reset_col] <= 4'b0;
                for (data_ch = 0; data_ch < 4; data_ch = data_ch + 1) begin
                    max_reg[data_ch][reset_col] <= {P_DATA_WIDTH{1'b0}};
                end
            end
        end else if (i_flush) begin
            pair_valid_reg <= 1'b0;
            pair_row_reg <= 4'd0;
            completed_count_reg <= 5'd0;
            frame_done_pending_reg <= 1'b0;
            touched_reg <= 16'b0;
            o_frame_done <= 1'b0;
            for (reset_col = 0; reset_col < 16; reset_col = reset_col + 1) begin
                seen_reg[reset_col] <= 4'b0;
            end
        end else begin
            o_frame_done <= 1'b0;
            if (i_frame_done) frame_done_pending_reg <= 1'b1;
            if (retire_w) begin
                touched_reg[selected_col_comb] <= 1'b0;
                seen_reg[selected_col_comb] <= 4'b0;
            end
            if (conv_accept_w) begin
                if (!pair_valid_reg || input_pair_row_w != pair_row_reg) begin
                    pair_valid_reg <= 1'b1;
                    pair_row_reg <= input_pair_row_w;
                    completed_count_reg <= 5'd0;
                end
                if (i_conv_addr[5] && i_conv_addr[0]) begin
                    completed_count_reg <= {1'b0,input_pool_col_w} + 5'd1;
                end
                touched_reg[input_pool_col_w] <= 1'b1;
                seen_reg[input_pool_col_w][input_slot_w] <= 1'b1;
                for (data_ch = 0; data_ch < 4; data_ch = data_ch + 1) begin
                    if (seen_reg[input_pool_col_w] == 0 ||
                        $signed(i_conv_data[(3-data_ch)*P_DATA_WIDTH +: P_DATA_WIDTH]) > max_reg[data_ch][input_pool_col_w]) begin
                        max_reg[data_ch][input_pool_col_w] <= $signed(i_conv_data[(3-data_ch)*P_DATA_WIDTH +: P_DATA_WIDTH]);
                    end
                end
            end
            if (frame_done_pending_reg && !i_conv_valid && touched_reg == 0) begin
                pair_valid_reg <= 1'b0;
                completed_count_reg <= 5'd0;
                frame_done_pending_reg <= 1'b0;
                o_frame_done <= 1'b1;
            end
        end
    end
endmodule
