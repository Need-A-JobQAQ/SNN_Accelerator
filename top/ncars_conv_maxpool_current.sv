module ncars_conv_maxpool_current #(
    parameter P_DATA_WIDTH = 26,
    parameter P_USE_9CYCLE = 0,
    // 真实权重：N-CARS MaxPool4，seed2026第80轮，16位Q4.12。
    // 权重只在这里配置，再传给下面四个PE；不需要额外权重文件。
    parameter [575:0] P_KERNEL_ON_WEIGHTS_PACKED = {
        // 输出通道0的ON卷积核，三行各三个权重。
        16'hFF3C, 16'hFDFF, 16'hFA3F,
        16'hFD81, 16'hFAEB, 16'hFEDE,
        16'h003D, 16'hF0B0, 16'h072A,
        // 输出通道1的ON卷积核，三行各三个权重。
        16'h0163, 16'h0969, 16'h0835,
        16'h080D, 16'h0252, 16'h033C,
        16'h0803, 16'hFCC6, 16'h07FC,
        // 输出通道2的ON卷积核，三行各三个权重。
        16'h0847, 16'hF7AB, 16'hFFA4,
        16'hFF5E, 16'h0440, 16'h0281,
        16'hDD2A, 16'hEAC5, 16'hEBB0,
        // 输出通道3的ON卷积核，三行各三个权重。
        16'h04DB, 16'hF6A6, 16'hFB38,
        16'hFBC6, 16'h05E4, 16'hFF02,
        16'hF9E6, 16'h0D24, 16'h0A31
    },
    parameter [575:0] P_KERNEL_OFF_WEIGHTS_PACKED = {
        // 输出通道0的OFF卷积核，三行各三个权重。
        16'h012D, 16'h027F, 16'hF4E5,
        16'h02FA, 16'h092C, 16'hFBD6,
        16'hFFBA, 16'h0F80, 16'h2096,
        // 输出通道1的OFF卷积核，三行各三个权重。
        16'hED84, 16'h0F46, 16'h0804,
        16'h159A, 16'hF22C, 16'h1011,
        16'h0E6E, 16'hF32B, 16'h12A3,
        // 输出通道2的OFF卷积核，三行各三个权重。
        16'hF7C7, 16'h0329, 16'h005A,
        16'h0119, 16'hFDC2, 16'hFDFB,
        16'h0512, 16'h0237, 16'h023B,
        // 输出通道3的OFF卷积核，三行各三个权重。
        16'hFB13, 16'h03D2, 16'h000D,
        16'h01BD, 16'hFD7A, 16'hFF85,
        16'h02D9, 16'hFA5C, 16'hFB48
    }
) (
    input wire clk,
    input wire rst_n,
    input wire i_flush,
    input wire i_start,
    output wire o_start_ready,
    input wire [1023:0] i_input_spike_vector_on,
    input wire [1023:0] i_input_spike_vector_off,
    output reg o_frame_written,
    input wire i_read_start,
    output wire o_read_ready,
    output wire o_read_busy,
    input wire i_release_read_buffer,
    input wire [3:0] i_current_rd_en,
    input wire [31:0] i_current_rd_addr,
    output wire [4*P_DATA_WIDTH-1:0] o_current_rd_data,
    output wire [3:0] o_current_rd_valid,
    output wire [1023:0] o_current_valid_bitmap,
    output wire [1:0] o_buffer_valid_bits,
    output wire o_write_buffer_sel,
    output wire o_read_buffer_sel
);
    reg frontend_busy_reg;
    wire write_ready_w, write_busy_w;
    wire conv_valid_w, conv_ready_w, conv_done_w;
    wire [9:0] conv_addr_w;
    wire [4*P_DATA_WIDTH-1:0] conv_data_w;
    wire pool_valid_w, pool_ready_w, pool_done_w;
    wire [7:0] pool_addr_w;
    wire [4*P_DATA_WIDTH-1:0] pool_data_w;
    wire [3:0] pool_write_mask_w;
    wire start_w = i_start && o_start_ready;
    wire pe_rst_n_w = rst_n && !i_flush;
    assign o_start_ready = !frontend_busy_reg && write_ready_w && !i_flush;
    assign pool_ready_w = write_busy_w;

    generate if (P_USE_9CYCLE) begin : g_serial
        event_driven_conv_pe_onoff_4ch_9cycle #(
            .P_NEURON_VALUE_TOTAL_BITS(P_DATA_WIDTH),
            .P_KERNEL_ON_WEIGHTS_PACKED(P_KERNEL_ON_WEIGHTS_PACKED),
            .P_KERNEL_OFF_WEIGHTS_PACKED(P_KERNEL_OFF_WEIGHTS_PACKED)
        ) u_conv (
            .clk(clk), .rst_n(pe_rst_n_w), .i_start(start_w),
            .i_input_spike_vector_on(i_input_spike_vector_on), .i_input_spike_vector_off(i_input_spike_vector_off),
            .i_current_ready(conv_ready_w), .o_current_valid(conv_valid_w), .o_current_addr(conv_addr_w),
            .o_current_data(conv_data_w), .o_current_active(), .o_done(conv_done_w)
        );
    end else begin : g_parallel
        event_driven_conv_top #(
            .P_NEURON_VALUE_TOTAL_BITS(P_DATA_WIDTH),
            .P_KERNEL_ON_WEIGHTS_PACKED(P_KERNEL_ON_WEIGHTS_PACKED),
            .P_KERNEL_OFF_WEIGHTS_PACKED(P_KERNEL_OFF_WEIGHTS_PACKED)
        ) u_conv (
            .clk(clk), .rst_n(pe_rst_n_w), .i_start(start_w),
            .i_input_spike_vector_on(i_input_spike_vector_on), .i_input_spike_vector_off(i_input_spike_vector_off),
            .i_current_ready(conv_ready_w), .o_current_valid(conv_valid_w), .o_current_addr(conv_addr_w),
            .o_current_data(conv_data_w), .o_current_active(), .o_done(conv_done_w),
            .o_total_retired_pixels(), .o_total_current_ram_writes(),
            .o_skipped_clean_retirements(), .o_priority_search_count()
        );
    end endgenerate

    sparse_signed_maxpool2x2_4ch #(.P_DATA_WIDTH(P_DATA_WIDTH)) u_pool (
        .clk(clk), .rst_n(rst_n), .i_flush(i_flush),
        .i_conv_valid(conv_valid_w), .o_conv_ready(conv_ready_w), .i_conv_addr(conv_addr_w),
        .i_conv_data(conv_data_w), .i_frame_done(conv_done_w),
        .o_pool_valid(pool_valid_w), .i_pool_ready(pool_ready_w), .o_pool_addr(pool_addr_w),
        .o_pool_data(pool_data_w), .o_pool_write_mask(pool_write_mask_w), .o_frame_done(pool_done_w)
    );
    conv_current_pingpong_buffer_4ch #(.P_DATA_WIDTH(P_DATA_WIDTH)) u_current (
        .clk(clk), .rst_n(rst_n), .i_flush(i_flush), .i_write_start(start_w),
        .o_write_ready(write_ready_w), .o_write_busy(write_busy_w),
        .i_current_wr_en(pool_write_mask_w & {4{pool_valid_w && pool_ready_w}}),
        .i_current_wr_addr(pool_addr_w), .i_current_wr_data(pool_data_w), .i_current_wr_done(pool_done_w),
        .i_read_start(i_read_start), .o_read_ready(o_read_ready), .o_read_busy(o_read_busy),
        .i_release_read_buffer(i_release_read_buffer), .i_current_rd_en(i_current_rd_en),
        .i_current_rd_addr(i_current_rd_addr), .o_current_rd_data(o_current_rd_data),
        .o_current_rd_valid(o_current_rd_valid), .o_current_valid_bitmap(o_current_valid_bitmap),
        .o_buffer_valid_bits(o_buffer_valid_bits), .o_write_buffer_sel(o_write_buffer_sel),
        .o_read_buffer_sel(o_read_buffer_sel)
    );
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            frontend_busy_reg <= 1'b0;
            o_frame_written <= 1'b0;
        end else if (i_flush) begin
            frontend_busy_reg <= 1'b0;
            o_frame_written <= 1'b0;
        end
        else begin
            o_frame_written <= pool_done_w;
            if (start_w) frontend_busy_reg <= 1'b1;
            if (pool_done_w) frontend_busy_reg <= 1'b0;
        end
    end
endmodule
