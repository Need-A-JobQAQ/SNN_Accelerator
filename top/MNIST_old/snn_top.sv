module snn_top #(
    parameter P_USE_ONOFF_INPUT = 1,
    parameter P_NUM_INPUT_PIXELS = P_USE_ONOFF_INPUT ? 1024 : 784,
    parameter P_INPUT_HEIGHT = P_USE_ONOFF_INPUT ? 32 : 28,
    parameter P_INPUT_WIDTH = P_USE_ONOFF_INPUT ? 32 : 28,
    parameter P_PIXEL_INTENSITY_BITS = P_USE_ONOFF_INPUT ? 1 : 8,
    parameter P_IMAGE_BRAM_DATA_WIDTH = 64,
    parameter P_IMAGE_BRAM_DEPTH = P_USE_ONOFF_INPUT ? 320 : 98,
    parameter P_PRNG_LFSR_WIDTH = 32,
    parameter P_T_MAX = P_USE_ONOFF_INPUT ? 10 : 100,
    parameter P_WEIGHT_BIT_WIDTH = 16,
    parameter P_NEURON_VALUE_TOTAL_BITS = 26,
    parameter P_NEURON_VALUE_FRAC_BITS = 12,
    parameter P_WEIGHT_BRAM_DATA_WIDTH = 64,
    parameter P_WEIGHT_BRAM_EFFECTIVE_DEPTH = P_USE_ONOFF_INPUT ? 256 : 392,
    parameter P_NUM_OUTPUT_NEURONS = P_USE_ONOFF_INPUT ? 2 : 10,
    parameter P_CONV_OUT_CHANNELS = P_USE_ONOFF_INPUT ? 4 : 2,
    parameter P_CONV_KERNEL_SIZE = 3,
    parameter P_CONV_PADDING = 1,
    parameter [P_CONV_KERNEL_SIZE * P_CONV_KERNEL_SIZE * P_WEIGHT_BIT_WIDTH - 1:0] P_CONV0_WEIGHTS_PACKED =
        {P_CONV_KERNEL_SIZE * P_CONV_KERNEL_SIZE * P_WEIGHT_BIT_WIDTH{1'b0}},
    parameter [P_CONV_KERNEL_SIZE * P_CONV_KERNEL_SIZE * P_WEIGHT_BIT_WIDTH - 1:0] P_CONV1_WEIGHTS_PACKED =
        {P_CONV_KERNEL_SIZE * P_CONV_KERNEL_SIZE * P_WEIGHT_BIT_WIDTH{1'b0}},
    parameter P_USE_SPARSE_CONV_LIF = 0,
    parameter P_USE_MULTICORE_CONV_LIF = P_USE_ONOFF_INPUT,
    parameter P_USE_BLOCK_AER_FC = P_USE_ONOFF_INPUT,
    parameter P_USE_EVENT_DRIVEN_CONV = P_USE_ONOFF_INPUT,
    // seed2026第80轮，Q4.12；高位开始依次为通道0到3的3x3核。
    parameter [575:0] P_KERNEL_ON_WEIGHTS_PACKED = {
        16'hFF3C,16'hFDFF,16'hFA3F,16'hFD81,16'hFAEB,16'hFEDE,16'h003D,16'hF0B0,16'h072A,
        16'h0163,16'h0969,16'h0835,16'h080D,16'h0252,16'h033C,16'h0803,16'hFCC6,16'h07FC,
        16'h0847,16'hF7AB,16'hFFA4,16'hFF5E,16'h0440,16'h0281,16'hDD2A,16'hEAC5,16'hEBB0,
        16'h04DB,16'hF6A6,16'hFB38,16'hFBC6,16'h05E4,16'hFF02,16'hF9E6,16'h0D24,16'h0A31},
    parameter [575:0] P_KERNEL_OFF_WEIGHTS_PACKED = {
        16'h012D,16'h027F,16'hF4E5,16'h02FA,16'h092C,16'hFBD6,16'hFFBA,16'h0F80,16'h2096,
        16'hED84,16'h0F46,16'h0804,16'h159A,16'hF22C,16'h1011,16'h0E6E,16'hF32B,16'h12A3,
        16'hF7C7,16'h0329,16'h005A,16'h0119,16'hFDC2,16'hFDFB,16'h0512,16'h0237,16'h023B,
        16'hFB13,16'h03D2,16'h000D,16'h01BD,16'hFD7A,16'hFF85,16'h02D9,16'hFA5C,16'hFB48},
    parameter P_AER_ARB_POLICY = 1
) (
    input wire clk,
    input wire rst_n,
    input wire i_start_new_image_processing,

    output wire [$clog2(P_NUM_OUTPUT_NEURONS)-1:0] o_predicted_label,
    output reg [31:0] o_perf_total_cycles,
    output reg [31:0] o_perf_total_aer_events,
    output reg [31:0] o_perf_last_aer_events,
    output reg [31:0] o_perf_last_aer_fc_cycles,
    output reg [31:0] o_perf_last_conv_cycles,
    output reg [31:0] o_perf_total_conv_cycles,
    output reg [31:0] o_perf_last_conv_lif_cycles,
    output reg [31:0] o_perf_total_conv_lif_cycles,
    output reg [31:0] o_perf_actual_time_steps,
    output reg [31:0] o_perf_last_conv_lif_skip_count,
    output reg [31:0] o_perf_last_conv_lif_update_count,
    output reg [31:0] o_perf_total_conv_lif_skip_count,
    output reg [31:0] o_perf_total_conv_lif_update_count,
    output reg [31:0] o_perf_last_core_fifo_max_count,
    output reg o_perf_early_stop,
    output wire o_perf_valid
);

    localparam LP_CURRENT_PIXELS = P_USE_ONOFF_INPUT ? 256 : P_NUM_INPUT_PIXELS;
    localparam LP_LOADER_PIXELS = P_USE_ONOFF_INPUT ? 2*P_NUM_INPUT_PIXELS : P_NUM_INPUT_PIXELS;
    localparam LP_NUM_CONV_FEATURES = P_CONV_OUT_CHANNELS * LP_CURRENT_PIXELS;
    localparam LP_CONV_AER_ADDR_WIDTH = $clog2(LP_NUM_CONV_FEATURES);
    localparam LP_BLOCK_AER_SIZE = 32;
    localparam LP_BLOCK_AER_ID_WIDTH = $clog2((LP_NUM_CONV_FEATURES + LP_BLOCK_AER_SIZE - 1) / LP_BLOCK_AER_SIZE);
    localparam [31:0] LP_NUM_CONV_FEATURES_32 = LP_NUM_CONV_FEATURES;
    localparam LP_CORE_EVENT_FIFO_DEPTH = P_USE_ONOFF_INPUT ? 256 : 32;
    localparam LP_AER_EVENT_FIFO_DEPTH = 512;
    localparam LP_BLOCK_EVENT_FIFO_DEPTH = 128;
    localparam LP_CORE_FIFO_COUNT_WIDTH = $clog2(LP_CORE_EVENT_FIFO_DEPTH + 1);
    localparam LP_AER_FIFO_COUNT_WIDTH = $clog2(LP_AER_EVENT_FIFO_DEPTH + 1);
    localparam LP_BLOCK_FIFO_COUNT_WIDTH = $clog2(LP_BLOCK_EVENT_FIFO_DEPTH + 1);

    wire [$clog2(P_T_MAX)-1:0] cu_current_time_step_t;
    wire cu_poisson_encoder_en;
    wire cu_linear_layer_start;
    wire cu_lif_layer_en;
    wire cu_output_logic_accum_en;
    wire cu_output_logic_decision_en;
    wire cu_snn_core_busy;
    wire cu_global_processing_done;

    wire [$clog2(P_IMAGE_BRAM_DEPTH)-1:0] img_loader_bram_addr;
    wire img_loader_bram_ena;
    wire signed [P_IMAGE_BRAM_DATA_WIDTH-1:0] img_bram_dout_raw;
    wire [LP_LOADER_PIXELS-1:0][P_PIXEL_INTENSITY_BITS-1:0] loaded_image_buffer;
    wire [LP_LOADER_PIXELS*P_PIXEL_INTENSITY_BITS-1:0] loaded_image_bits_w = loaded_image_buffer;
    wire img_loader_loading_busy;
    wire img_loader_load_done;
    // 输入预取与Current乒乓缓冲分别管理，只有实际接收后才覆盖Loader输出。
    wire sample_rst_n_w = rst_n && !(P_USE_ONOFF_INPUT && i_start_new_image_processing);
    reg input_load_start_reg;
    reg [$clog2(P_T_MAX)-1:0] input_load_step_reg;
    reg input_step_valid_reg;
    reg frontend_issue_pending_reg;
    wire sample_run_start_w = img_loader_load_done && (!P_USE_ONOFF_INPUT || input_load_step_reg == 0);
    wire [$clog2(P_IMAGE_BRAM_DEPTH)-1:0] input_base_addr_w = input_load_step_reg * 32;
    wire [4*P_NEURON_VALUE_TOTAL_BITS-1:0] current_4ch_data_w;
    wire [3:0] current_4ch_valid_w, current_4ch_en_w;
    wire [31:0] current_4ch_addr_w;
    wire current_read_busy_w;
    wire current_read_start_w;
    reg current_read_pending_reg;
    wire frontend_issue_w;

    wire [P_NUM_INPUT_PIXELS-1:0] encoded_spikes;
    wire encoded_spikes_valid;

    wire signed [LP_NUM_CONV_FEATURES-1:0][P_NEURON_VALUE_TOTAL_BITS-1:0] conv_currents;
    wire conv_currents_valid;
    wire conv_current_ch0_wr_en;
    wire [$clog2(P_NUM_INPUT_PIXELS)-1:0] conv_current_ch0_wr_addr;
    wire signed [P_NEURON_VALUE_TOTAL_BITS-1:0] conv_current_ch0_wr_data;
    wire conv_current_ch0_wr_active;
    wire conv_current_ch1_wr_en;
    wire [$clog2(P_NUM_INPUT_PIXELS)-1:0] conv_current_ch1_wr_addr;
    wire signed [P_NEURON_VALUE_TOTAL_BITS-1:0] conv_current_ch1_wr_data;
    wire conv_current_ch1_wr_active;
    wire conv_current_wr_done;
    wire [31:0] event_conv_total_retired_pixels;
    wire [31:0] event_conv_total_current_ram_writes;
    wire [31:0] event_conv_skipped_clean_retirements;
    wire [31:0] event_conv_priority_search_count;
    wire conv_current_buffer_valid;
    wire conv_current_ram_rd_en;
    wire [LP_CONV_AER_ADDR_WIDTH-1:0] conv_current_ram_rd_addr;
    wire signed [P_NEURON_VALUE_TOTAL_BITS-1:0] conv_current_ram_rd_data;
    wire conv_current_ram_rd_valid;
    wire conv_current_ch0_rd_en;
    wire [$clog2(LP_CURRENT_PIXELS)-1:0] conv_current_ch0_rd_addr;
    wire signed [P_NEURON_VALUE_TOTAL_BITS-1:0] conv_current_ch0_rd_data;
    wire conv_current_ch0_rd_valid;
    wire conv_current_ch1_rd_en;
    wire [$clog2(LP_CURRENT_PIXELS)-1:0] conv_current_ch1_rd_addr;
    wire signed [P_NEURON_VALUE_TOTAL_BITS-1:0] conv_current_ch1_rd_data;
    wire conv_current_ch1_rd_valid;
    wire [LP_NUM_CONV_FEATURES-1:0] conv_current_valid_bitmap;
    wire [P_NUM_INPUT_PIXELS-1:0] conv_current_read_spikes;
    wire conv_current_write_ready;
    wire conv_current_read_valid;
    wire conv_lif_input_valid_w;
    wire [LP_NUM_CONV_FEATURES-1:0] conv_lif_output_spikes;
    wire conv_lif_spikes_valid;
    wire conv_lif_layer_ready;

    wire conv_lif_event_valid;
    wire [LP_CONV_AER_ADDR_WIDTH-1:0] conv_lif_event_addr;
    wire conv_lif_event_frame_done;
    wire [31:0] conv_lif_skip_count;
    wire [31:0] conv_lif_update_count;
    wire [3:0][31:0] conv_lif_core_event_count;
    wire [3:0][LP_CORE_FIFO_COUNT_WIDTH-1:0] conv_lif_core_fifo_count;
    wire [3:0][LP_CORE_FIFO_COUNT_WIDTH-1:0] conv_lif_core_fifo_max_count;
    wire [LP_CORE_FIFO_COUNT_WIDTH-1:0] conv_lif_core_fifo_max_count_w;
    wire conv_lif_core_fifo_overflow;
    wire fifo_event_valid;
    wire [LP_CONV_AER_ADDR_WIDTH-1:0] fifo_event_addr;
    wire fifo_empty;
    wire fifo_full;
    wire [LP_AER_FIFO_COUNT_WIDTH-1:0] fifo_count;
    wire fifo_overflow;
    wire aer_event_valid;
    wire [LP_CONV_AER_ADDR_WIDTH-1:0] aer_event_addr;
    wire aer_event_frame_done;
    wire aer_event_ready;
    wire dense_aer_event_ready;
    wire block_packer_event_ready;
    wire block_packer_block_valid;
    wire [LP_BLOCK_AER_ID_WIDTH-1:0] block_packer_block_id;
    wire [LP_BLOCK_AER_SIZE-1:0] block_packer_block_mask;
    wire block_packer_block_ready;
    wire block_packer_frame_done;
    wire block_fifo_valid;
    wire [LP_BLOCK_AER_ID_WIDTH-1:0] block_fifo_id;
    wire [LP_BLOCK_AER_SIZE-1:0] block_fifo_mask;
    wire block_fifo_empty;
    wire block_fifo_full;
    wire [LP_BLOCK_FIFO_COUNT_WIDTH-1:0] block_fifo_count;
    wire block_fifo_overflow;
    wire block_fifo_read_ready;
    wire block_linear_ready;
    wire block_linear_frame_done;
    reg block_frame_done_pending_r;
    wire perf_aer_event_accept_w;

    assign conv_lif_input_valid_w = (P_USE_SPARSE_CONV_LIF || P_USE_MULTICORE_CONV_LIF) ?
                                    conv_current_buffer_valid : conv_currents_valid;
    /*
     * conv_layer_parallel 已精简为写流输出模块，不再维护旧版完整电流数组。
     * 当前主数据通路使用 conv_current_pingpong_buffer 的 RAM 读口；
     * 这里保留零值占位，避免旧 dense 路径出现无驱动信号。
     */
    assign conv_currents = {LP_NUM_CONV_FEATURES * P_NEURON_VALUE_TOTAL_BITS{1'b0}};
    assign conv_currents_valid = conv_current_buffer_valid;

    wire signed [P_NUM_OUTPUT_NEURONS-1:0][P_NEURON_VALUE_TOTAL_BITS-1:0] neuron_currents;
    wire neuron_currents_valid;

    wire [P_NUM_OUTPUT_NEURONS-1:0] lif_output_spikes;
    wire lif_spikes_valid;
    wire [$clog2(P_T_MAX + 1)-1:0] output_max_spike_count;
    wire [$clog2(P_T_MAX + 1)-1:0] output_second_max_spike_count;
    wire output_prediction_valid;
    wire output_early_stop;

    reg conv_layer_start_pending_r;
    reg conv_layer_actual_start_r;
    reg conv_layer_busy_r;
    reg frontend_active_r;
    reg frontend_poisson_en_r;
    reg [$clog2(P_T_MAX+1)-1:0] frontend_next_time_step_r;
    reg [$clog2(P_T_MAX)-1:0] frontend_time_step_r;
    reg conv_lif_control_pending_r;
    reg conv_lif_enable_pending_r;
    reg conv_lif_actual_enable_r;
    reg lif_layer_enable_pending_r;
    reg lif_layer_actual_enable_r;
    reg output_logic_accum_pending_r;
    reg output_logic_actual_accum_en_r;
    reg conv_lif_event_frame_done_pending_r;
    reg perf_processing_active_r;
    assign frontend_issue_w = frontend_active_r &&
        ((frontend_next_time_step_r == 0) || conv_lif_actual_enable_r ||
         (P_USE_ONOFF_INPUT && frontend_issue_pending_reg)) &&
        (frontend_next_time_step_r < P_T_MAX) && conv_current_write_ready &&
        !conv_layer_busy_r && !conv_layer_start_pending_r &&
        (!P_USE_ONOFF_INPUT || (input_step_valid_reg && !frontend_poisson_en_r));
    reg perf_aer_fc_active_r;
    reg perf_conv_active_r;
    reg perf_conv_lif_active_r;
    reg [31:0] perf_current_aer_events_r;
    reg [31:0] perf_current_aer_fc_cycles_r;
    reg [31:0] perf_current_conv_cycles_r;
    reg [31:0] perf_current_conv_lif_cycles_r;

    photo_input u_image_bram (
        .clka   (clk),
        .ena    (img_loader_bram_ena),
        .addra  (img_loader_bram_addr),
        .douta  (img_bram_dout_raw)
    );

    image_loader #(
        .P_NUM_INPUT_PIXELS       (LP_LOADER_PIXELS),
        .P_PIXEL_INTENSITY_BITS   (P_PIXEL_INTENSITY_BITS),
        .P_IMAGE_BRAM_DATA_WIDTH  (P_IMAGE_BRAM_DATA_WIDTH),
        .P_IMAGE_BRAM_DEPTH       (P_IMAGE_BRAM_DEPTH),
        .P_WORDS_PER_LOAD         (P_USE_ONOFF_INPUT ? 32 : P_IMAGE_BRAM_DEPTH)
    ) u_image_loader (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .i_load_image_start     (P_USE_ONOFF_INPUT ? input_load_start_reg : i_start_new_image_processing),
        .i_bram_base_addr       (P_USE_ONOFF_INPUT ? input_base_addr_w : {$clog2(P_IMAGE_BRAM_DEPTH){1'b0}}),
        .i_bram_dout_raw        (img_bram_dout_raw),
        .o_bram_addr            (img_loader_bram_addr),
        .o_bram_ena             (img_loader_bram_ena),
        .o_image_buffer_out     (loaded_image_buffer),
        .o_loading_busy         (img_loader_loading_busy),
        .o_load_done            (img_loader_load_done)
    );

    control_unit #(
        .P_T_MAX (P_T_MAX)
    ) u_control_unit (
        .clk                         (clk),
        .rst_n                       (sample_rst_n_w),
        .i_global_start_signal       (sample_run_start_w),
        .i_datapath_step_done        (lif_spikes_valid),
        .i_early_stop                (P_USE_ONOFF_INPUT ? 1'b0 : output_early_stop),
        .o_current_time_step_t       (cu_current_time_step_t),
        .o_poisson_encoder_en        (cu_poisson_encoder_en),
        .o_linear_layer_start        (cu_linear_layer_start),
        .o_lif_layer_en              (cu_lif_layer_en),
        .o_output_logic_accum_en     (cu_output_logic_accum_en),
        .o_output_logic_decision_en  (cu_output_logic_decision_en),
        .o_snn_busy                  (cu_snn_core_busy),
        .o_global_processing_done    (cu_global_processing_done)
    );

    generate if (!P_USE_ONOFF_INPUT) begin : g_poisson_input
    poisson_encoder #(
        .P_NUM_INPUT_PIXELS         (P_NUM_INPUT_PIXELS),
        .P_PIXEL_INTENSITY_BITS     (P_PIXEL_INTENSITY_BITS),
        .P_PRNG_LFSR_WIDTH          (P_PRNG_LFSR_WIDTH),
        .P_T_MAX                    (P_T_MAX)
    ) u_poisson_encoder (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .i_enable_enc           (frontend_poisson_en_r),
        .i_time_step_t          (frontend_time_step_r),
        .i_image_pixel_data     (loaded_image_buffer),
        .o_spike_vector_reg     (encoded_spikes),
        .o_spikes_valid_reg     (encoded_spikes_valid)
    );
    end else begin : g_onoff_input
        assign encoded_spikes = loaded_image_bits_w[LP_LOADER_PIXELS-1 -: P_NUM_INPUT_PIXELS];
        assign encoded_spikes_valid = input_step_valid_reg;
    end endgenerate

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            input_load_start_reg <= 1'b0;
            input_load_step_reg <= 0;
            input_step_valid_reg <= 1'b0;
        end else begin
            input_load_start_reg <= 1'b0;
            if (i_start_new_image_processing) begin
                input_load_start_reg <= P_USE_ONOFF_INPUT;
                input_load_step_reg <= 0;
                input_step_valid_reg <= 1'b0;
            end else if (P_USE_ONOFF_INPUT) begin
                if (img_loader_load_done) input_step_valid_reg <= 1'b1;
                if (conv_layer_actual_start_r) begin
                    input_step_valid_reg <= 1'b0;
                    if (input_load_step_reg < P_T_MAX-1) begin
                        input_load_step_reg <= input_load_step_reg + 1'b1;
                        input_load_start_reg <= 1'b1;
                    end
                end
            end
        end
    end

    /*
     * 前端时间步发射器。
     * 后级仍由 control_unit 按 lif_spikes_valid 严格推进；
     * 这里仅在双缓存允许时提前发射下一时间步的 Poisson 编码和卷积。
     */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            frontend_active_r <= 1'b0;
            frontend_poisson_en_r <= 1'b0;
            frontend_next_time_step_r <= {$clog2(P_T_MAX+1){1'b0}};
            frontend_time_step_r <= {$clog2(P_T_MAX){1'b0}};
        end else begin
            frontend_poisson_en_r <= 1'b0;

            if (i_start_new_image_processing) begin
                frontend_active_r <= 1'b0;
                frontend_next_time_step_r <= {$clog2(P_T_MAX+1){1'b0}};
                frontend_time_step_r <= {$clog2(P_T_MAX){1'b0}};
            end else if (cu_global_processing_done) begin
                frontend_active_r <= 1'b0;
                frontend_next_time_step_r <= {$clog2(P_T_MAX+1){1'b0}};
            end else if (sample_run_start_w) begin
                frontend_active_r <= 1'b1;
                frontend_next_time_step_r <= {$clog2(P_T_MAX+1){1'b0}};
            end else if (frontend_issue_w) begin
                frontend_poisson_en_r <= 1'b1;
                frontend_time_step_r <= frontend_next_time_step_r[$clog2(P_T_MAX)-1:0];
                frontend_next_time_step_r <= frontend_next_time_step_r + 1'b1;
            end
        end
    end

    // 保存后端发出的单拍许可，输入晚到时不会漏掉下一时间步。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) frontend_issue_pending_reg <= 1'b0;
        else if (i_start_new_image_processing || cu_global_processing_done) frontend_issue_pending_reg <= 1'b0;
        else if (frontend_issue_w) frontend_issue_pending_reg <= 1'b0;
        else if (conv_lif_actual_enable_r) frontend_issue_pending_reg <= 1'b1;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            conv_layer_start_pending_r <= 1'b0;
            conv_layer_actual_start_r <= 1'b0;
        end else begin
            conv_layer_actual_start_r <= 1'b0;
            if (i_start_new_image_processing) begin
                conv_layer_start_pending_r <= 1'b0;
            end else if (frontend_poisson_en_r) begin
                conv_layer_start_pending_r <= 1'b1;
            end

            /*
             * 只有当当前时间步的泊松脉冲真正产生出来，且写 buffer 可用时，
             * 才正式启动卷积层，防止提前覆盖尚未释放的 current buffer。
             */
            if (conv_layer_start_pending_r &&
                encoded_spikes_valid &&
                conv_current_write_ready &&
                !conv_layer_busy_r) begin
                conv_layer_actual_start_r <= 1'b1;
                conv_layer_start_pending_r <= 1'b0;
            end
        end
    end

    /*
     * 卷积写流忙标志。
     * 前端发射器用它保证 conv_layer_parallel 同一时刻只处理一个时间步。
     */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            conv_layer_busy_r <= 1'b0;
        end else if (i_start_new_image_processing) begin
            conv_layer_busy_r <= 1'b0;
        end else if (conv_layer_actual_start_r) begin
            conv_layer_busy_r <= 1'b1;
        end else if (conv_current_wr_done) begin
            conv_layer_busy_r <= 1'b0;
        end
    end

    generate if (P_USE_ONOFF_INPUT) begin : g_onoff_frontend
        wire conv_valid_w, conv_ready_w, conv_done_w;
        wire [9:0] conv_addr_w;
        wire [4*P_NEURON_VALUE_TOTAL_BITS-1:0] conv_data_w, pool_data_w;
        wire pool_valid_w, pool_done_w, write_busy_w;
        wire [7:0] pool_addr_w;
        wire [3:0] pool_mask_w;
        event_driven_conv_top #(
            .P_NEURON_VALUE_TOTAL_BITS(P_NEURON_VALUE_TOTAL_BITS),
            .P_KERNEL_ON_WEIGHTS_PACKED(P_KERNEL_ON_WEIGHTS_PACKED),
            .P_KERNEL_OFF_WEIGHTS_PACKED(P_KERNEL_OFF_WEIGHTS_PACKED)
        ) u_conv (
            .clk(clk), .rst_n(sample_rst_n_w), .i_start(conv_layer_actual_start_r),
            .i_input_spike_vector_on(loaded_image_bits_w[2047:1024]),
            .i_input_spike_vector_off(loaded_image_bits_w[1023:0]),
            .i_current_ready(conv_ready_w), .o_current_valid(conv_valid_w),
            .o_current_addr(conv_addr_w), .o_current_data(conv_data_w), .o_current_active(),
            .o_done(conv_done_w), .o_total_retired_pixels(event_conv_total_retired_pixels),
            .o_total_current_ram_writes(event_conv_total_current_ram_writes),
            .o_skipped_clean_retirements(event_conv_skipped_clean_retirements),
            .o_priority_search_count(event_conv_priority_search_count)
        );
        sparse_signed_maxpool2x2_4ch #(.P_DATA_WIDTH(P_NEURON_VALUE_TOTAL_BITS)) u_pool (
            .clk(clk), .rst_n(rst_n), .i_flush(i_start_new_image_processing),
            .i_conv_valid(conv_valid_w), .o_conv_ready(conv_ready_w),
            .i_conv_addr(conv_addr_w), .i_conv_data(conv_data_w), .i_frame_done(conv_done_w),
            .o_pool_valid(pool_valid_w), .i_pool_ready(write_busy_w), .o_pool_addr(pool_addr_w),
            .o_pool_data(pool_data_w), .o_pool_write_mask(pool_mask_w), .o_frame_done(pool_done_w)
        );
        conv_current_pingpong_buffer_4ch #(.P_DATA_WIDTH(P_NEURON_VALUE_TOTAL_BITS)) u_current (
            .clk(clk), .rst_n(rst_n), .i_flush(i_start_new_image_processing),
            .i_write_start(conv_layer_actual_start_r), .o_write_ready(conv_current_write_ready),
            .o_write_busy(write_busy_w),
            .i_current_wr_en(pool_mask_w & {4{pool_valid_w && write_busy_w}}),
            .i_current_wr_addr(pool_addr_w), .i_current_wr_data(pool_data_w), .i_current_wr_done(pool_done_w),
            .i_read_start(current_read_start_w), .o_read_ready(conv_current_read_valid),
            .o_read_busy(current_read_busy_w), .i_release_read_buffer(conv_lif_spikes_valid),
            .i_current_rd_en(current_4ch_en_w), .i_current_rd_addr(current_4ch_addr_w),
            .o_current_rd_data(current_4ch_data_w), .o_current_rd_valid(current_4ch_valid_w),
            .o_current_valid_bitmap(conv_current_valid_bitmap), .o_buffer_valid_bits(),
            .o_write_buffer_sel(), .o_read_buffer_sel()
        );
        assign conv_current_wr_done = pool_done_w;
        assign conv_current_buffer_valid = pool_done_w;
        assign conv_current_read_spikes = 0;
        assign conv_current_ch0_rd_data = 0;
        assign conv_current_ch1_rd_data = 0;
        assign conv_current_ch0_rd_valid = 0;
        assign conv_current_ch1_rd_valid = 0;
        assign conv_current_ram_rd_data = 0;
        assign conv_current_ram_rd_valid = 0;
    end else begin : g_legacy_frontend
    conv_layer_parallel #(
        .P_INPUT_HEIGHT             (P_INPUT_HEIGHT),
        .P_INPUT_WIDTH              (P_INPUT_WIDTH),
        .P_NUM_INPUT_PIXELS         (P_NUM_INPUT_PIXELS),
        .P_NUM_OUTPUT_CHANNELS      (P_CONV_OUT_CHANNELS),
        .P_KERNEL_SIZE              (P_CONV_KERNEL_SIZE),
        .P_PADDING                  (P_CONV_PADDING),
        .P_WEIGHT_BIT_WIDTH         (P_WEIGHT_BIT_WIDTH),
        .P_NEURON_VALUE_TOTAL_BITS  (P_NEURON_VALUE_TOTAL_BITS),
        .P_USE_EVENT_DRIVEN_CONV    (P_USE_EVENT_DRIVEN_CONV),
        .P_CONV0_WEIGHTS_PACKED     (P_CONV0_WEIGHTS_PACKED),
        .P_CONV1_WEIGHTS_PACKED     (P_CONV1_WEIGHTS_PACKED)
    ) u_conv_layer_parallel (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .i_calc_start           (conv_layer_actual_start_r),
        .i_input_spike_vector   (encoded_spikes),
        .o_current_ch0_wr_en    (conv_current_ch0_wr_en),
        .o_current_ch0_wr_addr  (conv_current_ch0_wr_addr),
        .o_current_ch0_wr_data  (conv_current_ch0_wr_data),
        .o_current_ch0_wr_active(conv_current_ch0_wr_active),
        .o_current_ch1_wr_en    (conv_current_ch1_wr_en),
        .o_current_ch1_wr_addr  (conv_current_ch1_wr_addr),
        .o_current_ch1_wr_data  (conv_current_ch1_wr_data),
        .o_current_ch1_wr_active(conv_current_ch1_wr_active),
        .o_current_wr_done      (conv_current_wr_done),
        .o_total_retired_pixels (event_conv_total_retired_pixels),
        .o_total_current_ram_writes(event_conv_total_current_ram_writes),
        .o_skipped_clean_retirements(event_conv_skipped_clean_retirements),
        .o_priority_search_count(event_conv_priority_search_count)
    );

    conv_current_pingpong_buffer #(
        .P_NUM_INPUT_PIXELS         (P_NUM_INPUT_PIXELS),
        .P_NUM_OUTPUT_CHANNELS      (P_CONV_OUT_CHANNELS),
        .P_NEURON_VALUE_TOTAL_BITS  (P_NEURON_VALUE_TOTAL_BITS)
    ) u_conv_current_pingpong_buffer (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .i_flush                (i_start_new_image_processing),
        .i_clear                (1'b0),
        .i_write_start          (conv_layer_actual_start_r),
        .i_write_spike_vector   (encoded_spikes),
        .i_current_ch0_wr_en    (conv_current_ch0_wr_en),
        .i_current_ch0_wr_addr  (conv_current_ch0_wr_addr),
        .i_current_ch0_wr_data  (conv_current_ch0_wr_data),
        .i_current_ch0_wr_active(conv_current_ch0_wr_active),
        .i_current_ch1_wr_en    (conv_current_ch1_wr_en),
        .i_current_ch1_wr_addr  (conv_current_ch1_wr_addr),
        .i_current_ch1_wr_data  (conv_current_ch1_wr_data),
        .i_current_ch1_wr_active(conv_current_ch1_wr_active),
        .i_current_wr_done      (conv_current_wr_done),
        .i_read_start           (conv_lif_actual_enable_r),
        .i_release_read_buffer  (conv_lif_spikes_valid),
        .i_current_ch0_rd_en    (conv_current_ch0_rd_en),
        .i_current_ch0_rd_addr  (conv_current_ch0_rd_addr),
        .o_current_ch0_rd_data  (conv_current_ch0_rd_data),
        .o_current_ch0_rd_valid (conv_current_ch0_rd_valid),
        .i_current_ch1_rd_en    (conv_current_ch1_rd_en),
        .i_current_ch1_rd_addr  (conv_current_ch1_rd_addr),
        .o_current_ch1_rd_data  (conv_current_ch1_rd_data),
        .o_current_ch1_rd_valid (conv_current_ch1_rd_valid),
        .i_current_rd_en        (conv_current_ram_rd_en),
        .i_current_rd_addr      (conv_current_ram_rd_addr),
        .o_current_rd_data      (conv_current_ram_rd_data),
        .o_current_rd_valid     (conv_current_ram_rd_valid),
        .o_current_buffer_valid (conv_current_buffer_valid),
        .o_write_ready          (conv_current_write_ready),
        .o_read_valid           (conv_current_read_valid),
        .o_read_spike_vector    (conv_current_read_spikes),
        .o_write_buffer_sel     (),
        .o_read_buffer_sel      (),
        .o_buffer_valid_bits    (),
        .o_current_valid_bitmap (conv_current_valid_bitmap)
    );

        assign current_4ch_data_w = 0;
        assign current_4ch_valid_w = 0;
        assign current_read_busy_w = 0;
    end endgenerate

    // 四通道缓存先锁定读Bank，再启动LIF以采样该Bank的bitmap。
    assign current_read_start_w = P_USE_ONOFF_INPUT && conv_lif_control_pending_r &&
        conv_lif_enable_pending_r && conv_lif_layer_ready && conv_current_read_valid &&
        !current_read_pending_reg;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) current_read_pending_reg <= 1'b0;
        else if (i_start_new_image_processing || conv_lif_actual_enable_r) current_read_pending_reg <= 1'b0;
        else if (current_read_start_w) current_read_pending_reg <= 1'b1;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            conv_lif_control_pending_r <= 1'b0;
            conv_lif_enable_pending_r <= 1'b0;
            conv_lif_actual_enable_r <= 1'b0;
        end else begin
            conv_lif_actual_enable_r <= 1'b0;

            if (i_start_new_image_processing) begin
                conv_lif_control_pending_r <= 1'b0;
                conv_lif_enable_pending_r <= 1'b0;
            end

            if (cu_lif_layer_en) begin
                conv_lif_control_pending_r <= 1'b1;
            end

            if (conv_lif_input_valid_w) begin
                conv_lif_enable_pending_r <= 1'b1;
            end

            /*
             * 并行卷积层可能早于 conv_lif_layer 的清零阶段完成。
             * 因此分别记住“控制单元允许处理本时间步”和“卷积电流已有效”，
             * 只有二者同时满足才启动 conv_lif，避免 AER/FC 后级跨时间步乱序。
             */
            if (conv_lif_control_pending_r && conv_lif_enable_pending_r && conv_lif_layer_ready &&
                (!P_USE_ONOFF_INPUT || (current_read_pending_reg && current_read_busy_w))) begin
                conv_lif_actual_enable_r <= 1'b1;
                conv_lif_control_pending_r <= 1'b0;
                conv_lif_enable_pending_r <= 1'b0;
            end
        end
    end

    /*
     * 卷积后 LIF 层可切换版本。
     * P_USE_SPARSE_CONV_LIF=0 使用原始逐地址更新版本；
     * P_USE_SPARSE_CONV_LIF=1 使用感受野/膜电位状态联合感知的稀疏跳过版本。
     */
    generate
        if (P_USE_MULTICORE_CONV_LIF) begin : gen_multicore_conv_lif
            conv_lif_sparse_multicore #(
                .P_NUM_NEURONS               (LP_NUM_CONV_FEATURES),
                .P_NUM_CORES                 (4),
                .P_CORE_NUM_NEURONS          (LP_NUM_CONV_FEATURES / 4),
                .P_NUM_INPUT_PIXELS          (LP_CURRENT_PIXELS),
                .P_INPUT_HEIGHT              (P_USE_ONOFF_INPUT ? 16 : P_INPUT_HEIGHT),
                .P_INPUT_WIDTH               (P_USE_ONOFF_INPUT ? 16 : P_INPUT_WIDTH),
                .P_CURRENT_CHANNELS          (P_USE_ONOFF_INPUT ? 4 : 2),
                .P_V_THRESHOLD_FIXED         (P_USE_ONOFF_INPUT ? (1 << (P_NEURON_VALUE_FRAC_BITS-2)) : (1 << P_NEURON_VALUE_FRAC_BITS)),
                .P_KERNEL_SIZE               (P_CONV_KERNEL_SIZE),
                .P_PADDING                   (P_CONV_PADDING),
                .P_NEURON_VALUE_TOTAL_BITS   (P_NEURON_VALUE_TOTAL_BITS),
                .P_NEURON_VALUE_FRAC_BITS    (P_NEURON_VALUE_FRAC_BITS),
                .P_SKIP_THRESHOLD_SHIFT      (5),
                .P_CORE_EVENT_FIFO_DEPTH     (LP_CORE_EVENT_FIFO_DEPTH),
                .P_ARB_POLICY                (P_AER_ARB_POLICY)
            ) u_conv_lif_sparse_multicore (
                .clk                    (clk),
                .rst_n                  (sample_rst_n_w),
                .i_enable_layer         (conv_lif_actual_enable_r),
                .i_input_spike_vector   (conv_current_read_spikes[LP_CURRENT_PIXELS-1:0]),
                .i_current_4ch_data     (current_4ch_data_w),
                .i_current_4ch_valid    (current_4ch_valid_w),
                .o_current_4ch_en       (current_4ch_en_w),
                .o_current_4ch_addr     (current_4ch_addr_w),
                .i_event_ready         (!fifo_full),
                .i_current_valid_bitmap (conv_current_valid_bitmap),
                .i_all_currents_I       (conv_currents),
                .i_current_ch0_rd_data  (conv_current_ch0_rd_data),
                .i_current_ch0_rd_valid (conv_current_ch0_rd_valid),
                .i_current_ch1_rd_data  (conv_current_ch1_rd_data),
                .i_current_ch1_rd_valid (conv_current_ch1_rd_valid),
                .o_current_ch0_rd_en    (conv_current_ch0_rd_en),
                .o_current_ch0_rd_addr  (conv_current_ch0_rd_addr),
                .o_current_ch1_rd_en    (conv_current_ch1_rd_en),
                .o_current_ch1_rd_addr  (conv_current_ch1_rd_addr),
                .o_all_spikes_out       (conv_lif_output_spikes),
                .o_all_spikes_valid     (conv_lif_spikes_valid),
                .o_event_valid          (conv_lif_event_valid),
                .o_event_addr           (conv_lif_event_addr),
                .o_event_frame_done     (conv_lif_event_frame_done),
                .o_layer_ready          (conv_lif_layer_ready),
                .o_skip_count           (conv_lif_skip_count),
                .o_update_count         (conv_lif_update_count),
                .o_core_event_count     (conv_lif_core_event_count),
                .o_core_fifo_count      (conv_lif_core_fifo_count),
                .o_core_fifo_max_count  (conv_lif_core_fifo_max_count),
                .o_core_fifo_overflow   (conv_lif_core_fifo_overflow)
            );

            assign conv_current_ram_rd_en = 1'b0;
            assign conv_current_ram_rd_addr = {LP_CONV_AER_ADDR_WIDTH{1'b0}};
        end else if (P_USE_SPARSE_CONV_LIF) begin : gen_sparse_conv_lif
            conv_lif_layer_sparse #(
                .P_NUM_NEURONS               (LP_NUM_CONV_FEATURES),
                .P_NUM_INPUT_PIXELS          (P_NUM_INPUT_PIXELS),
                .P_INPUT_HEIGHT              (P_INPUT_HEIGHT),
                .P_INPUT_WIDTH               (P_INPUT_WIDTH),
                .P_KERNEL_SIZE               (P_CONV_KERNEL_SIZE),
                .P_PADDING                   (P_CONV_PADDING),
                .P_NEURON_VALUE_TOTAL_BITS   (P_NEURON_VALUE_TOTAL_BITS),
                .P_NEURON_VALUE_FRAC_BITS    (P_NEURON_VALUE_FRAC_BITS),
                .P_SKIP_THRESHOLD_SHIFT      (5)
            ) u_conv_lif_layer_sparse (
                .clk                    (clk),
                .rst_n                  (rst_n),
                .i_enable_layer         (conv_lif_actual_enable_r),
                .i_input_spike_vector   (conv_current_read_spikes),
                .i_current_valid_bitmap (conv_current_valid_bitmap),
                .i_all_currents_I       (conv_currents),
                .i_current_ram_rd_data  (conv_current_ram_rd_data),
                .i_current_ram_rd_valid (conv_current_ram_rd_valid),
                .o_current_ram_rd_en    (conv_current_ram_rd_en),
                .o_current_ram_rd_addr  (conv_current_ram_rd_addr),
                .o_all_spikes_out       (conv_lif_output_spikes),
                .o_all_spikes_valid     (conv_lif_spikes_valid),
                .o_event_valid          (conv_lif_event_valid),
                .o_event_addr           (conv_lif_event_addr),
                .o_event_frame_done     (conv_lif_event_frame_done),
                .o_layer_ready          (conv_lif_layer_ready),
                .o_skip_count           (conv_lif_skip_count),
                .o_update_count         (conv_lif_update_count)
            );

            assign conv_lif_core_fifo_overflow = 1'b0;
            assign conv_lif_core_event_count = {4 * 32{1'b0}};
            assign conv_lif_core_fifo_count = {4 * LP_CORE_FIFO_COUNT_WIDTH{1'b0}};
            assign conv_lif_core_fifo_max_count = {4 * LP_CORE_FIFO_COUNT_WIDTH{1'b0}};
            assign conv_current_ch0_rd_en = 1'b0;
            assign conv_current_ch0_rd_addr = {($clog2(P_NUM_INPUT_PIXELS)){1'b0}};
            assign conv_current_ch1_rd_en = 1'b0;
            assign conv_current_ch1_rd_addr = {($clog2(P_NUM_INPUT_PIXELS)){1'b0}};
        end else begin : gen_dense_conv_lif
            conv_lif_layer #(
                .P_NUM_NEURONS               (LP_NUM_CONV_FEATURES),
                .P_NEURON_VALUE_TOTAL_BITS   (P_NEURON_VALUE_TOTAL_BITS),
                .P_NEURON_VALUE_FRAC_BITS    (P_NEURON_VALUE_FRAC_BITS)
            ) u_conv_lif_layer (
                .clk                    (clk),
                .rst_n                  (rst_n),
                .i_enable_layer         (conv_lif_actual_enable_r),
                .i_all_currents_I       (conv_currents),
                .o_all_spikes_out       (conv_lif_output_spikes),
                .o_all_spikes_valid     (conv_lif_spikes_valid),
                .o_event_valid          (conv_lif_event_valid),
                .o_event_addr           (conv_lif_event_addr),
                .o_event_frame_done     (conv_lif_event_frame_done),
                .o_layer_ready          (conv_lif_layer_ready)
            );

            assign conv_lif_skip_count = 32'd0;
            assign conv_lif_update_count = conv_lif_spikes_valid ? LP_NUM_CONV_FEATURES_32 : 32'd0;
            assign conv_lif_core_fifo_overflow = 1'b0;
            assign conv_lif_core_event_count = {4 * 32{1'b0}};
            assign conv_lif_core_fifo_count = {4 * LP_CORE_FIFO_COUNT_WIDTH{1'b0}};
            assign conv_lif_core_fifo_max_count = {4 * LP_CORE_FIFO_COUNT_WIDTH{1'b0}};
            assign conv_current_ram_rd_en = 1'b0;
            assign conv_current_ram_rd_addr = {LP_CONV_AER_ADDR_WIDTH{1'b0}};
            assign conv_current_ch0_rd_en = 1'b0;
            assign conv_current_ch0_rd_addr = {($clog2(P_NUM_INPUT_PIXELS)){1'b0}};
            assign conv_current_ch1_rd_en = 1'b0;
            assign conv_current_ch1_rd_addr = {($clog2(P_NUM_INPUT_PIXELS)){1'b0}};
        end
    endgenerate
    aer_event_fifo #(
        .P_ADDR_WIDTH           (LP_CONV_AER_ADDR_WIDTH),
        .P_FIFO_DEPTH           (LP_AER_EVENT_FIFO_DEPTH)
    ) u_aer_event_fifo (
        .clk                    (clk),
        .rst_n                  (sample_rst_n_w),
        .i_clear                (conv_lif_actual_enable_r),
        // FIFO输入是写请求，多核输出是可暂停的valid；只在完成握手时入队。
        .i_event_valid          (conv_lif_event_valid && (!P_USE_ONOFF_INPUT || !fifo_full)),
        .i_event_addr           (conv_lif_event_addr),
        .i_event_ready          (aer_event_ready),
        .o_event_valid          (fifo_event_valid),
        .o_event_addr           (fifo_event_addr),
        .o_empty                (fifo_empty),
        .o_full                 (fifo_full),
        .o_count                (fifo_count),
        .o_overflow             (fifo_overflow)
    );

    /*
     * AER 事件现在由 conv_lif_layer 边处理边写入 FIFO。
     * 等卷积 LIF 处理完并且 FIFO 已排空后，再通知 AER 全连接层本时间步结束。
     */
    assign aer_event_valid = fifo_event_valid;
    assign aer_event_addr = fifo_event_addr;
    assign aer_event_frame_done = conv_lif_event_frame_done_pending_r && fifo_empty;
    assign conv_lif_core_fifo_max_count_w =
        (conv_lif_core_fifo_max_count[0] >= conv_lif_core_fifo_max_count[1] &&
         conv_lif_core_fifo_max_count[0] >= conv_lif_core_fifo_max_count[2] &&
         conv_lif_core_fifo_max_count[0] >= conv_lif_core_fifo_max_count[3]) ? conv_lif_core_fifo_max_count[0] :
        (conv_lif_core_fifo_max_count[1] >= conv_lif_core_fifo_max_count[2] &&
         conv_lif_core_fifo_max_count[1] >= conv_lif_core_fifo_max_count[3]) ? conv_lif_core_fifo_max_count[1] :
        (conv_lif_core_fifo_max_count[2] >= conv_lif_core_fifo_max_count[3]) ? conv_lif_core_fifo_max_count[2] :
                                                                                conv_lif_core_fifo_max_count[3];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            conv_lif_event_frame_done_pending_r <= 1'b0;
        end else begin
            if (conv_lif_actual_enable_r) begin
                conv_lif_event_frame_done_pending_r <= 1'b0;
            end else if (conv_lif_event_frame_done) begin
                conv_lif_event_frame_done_pending_r <= 1'b1;
            end else if (aer_event_frame_done) begin
                conv_lif_event_frame_done_pending_r <= 1'b0;
            end
        end
    end

    /*
     * AER 全连接层可选路径。
     * 普通路径：每个 spike 地址读一次权重；
     * Block-Mask 路径：先把相邻地址事件打包，再按 group4 粒度减少重复权重读取。
     */
    generate
        if (P_USE_BLOCK_AER_FC) begin : gen_block_aer_fc
            assign aer_event_ready = block_packer_event_ready;
            assign block_packer_block_ready = !block_fifo_full;
            assign block_fifo_read_ready = block_linear_ready && !block_linear_frame_done;
            assign block_linear_frame_done = block_frame_done_pending_r && block_fifo_empty;
            assign dense_aer_event_ready = 1'b0;

            aer_to_block_mask_packer #(
                .P_EVENT_ADDR_WIDTH    (LP_CONV_AER_ADDR_WIDTH),
                .P_BLOCK_SIZE          (LP_BLOCK_AER_SIZE),
                .P_BLOCK_ID_WIDTH      (LP_BLOCK_AER_ID_WIDTH)
            ) u_aer_to_block_mask_packer (
                .clk                    (clk),
                .rst_n                  (rst_n),
                .i_clear                (conv_lif_actual_enable_r),
                .i_event_valid          (aer_event_valid),
                .i_event_addr           (aer_event_addr),
                .i_event_frame_done     (aer_event_frame_done),
                .o_event_ready          (block_packer_event_ready),
                .o_block_valid          (block_packer_block_valid),
                .o_block_id             (block_packer_block_id),
                .o_block_mask           (block_packer_block_mask),
                .i_block_ready          (block_packer_block_ready),
                .o_block_frame_done     (block_packer_frame_done)
            );

            block_event_fifo #(
                .P_BLOCK_ID_WIDTH      (LP_BLOCK_AER_ID_WIDTH),
                .P_BLOCK_SIZE          (LP_BLOCK_AER_SIZE),
                .P_FIFO_DEPTH          (LP_BLOCK_EVENT_FIFO_DEPTH)
            ) u_block_event_fifo (
                .clk                    (clk),
                .rst_n                  (rst_n),
                .i_clear                (conv_lif_actual_enable_r),
                .i_block_valid          (block_packer_block_valid && (!P_USE_ONOFF_INPUT || !block_fifo_full)),
                .i_block_id             (block_packer_block_id),
                .i_block_mask           (block_packer_block_mask),
                .i_block_ready          (block_fifo_read_ready),
                .o_block_valid          (block_fifo_valid),
                .o_block_id             (block_fifo_id),
                .o_block_mask           (block_fifo_mask),
                .o_empty                (block_fifo_empty),
                .o_full                 (block_fifo_full),
                .o_count                (block_fifo_count),
                .o_overflow             (block_fifo_overflow)
            );

            block_aer_linear_layer #(
                .P_USE_NCARS_WEIGHTS        (P_USE_ONOFF_INPUT),
                .P_NUM_INPUT_EVENTS        (LP_NUM_CONV_FEATURES),
                .P_BLOCK_SIZE              (LP_BLOCK_AER_SIZE),
                .P_BLOCK_ID_WIDTH          (LP_BLOCK_AER_ID_WIDTH),
                .P_WEIGHT_BIT_WIDTH        (P_WEIGHT_BIT_WIDTH),
                .P_NEURON_VALUE_TOTAL_BITS (P_NEURON_VALUE_TOTAL_BITS),
                .P_NEURON_VALUE_FRAC_BITS  (P_NEURON_VALUE_FRAC_BITS),
                .P_BRAM_DATA_WIDTH         (P_WEIGHT_BRAM_DATA_WIDTH),
                .P_BRAM_ADDR_WIDTH         ($clog2(P_WEIGHT_BRAM_EFFECTIVE_DEPTH)),
                .P_BRAM_READ_LATENCY       (2),
                .P_NUM_OUTPUT_NEURONS      (P_NUM_OUTPUT_NEURONS)
            ) u_block_aer_linear_layer (
                .clk                       (clk),
                .rst_n                     (sample_rst_n_w),
                .i_start                   (conv_lif_actual_enable_r),
                .i_block_valid             (block_fifo_valid),
                .i_block_id                (block_fifo_id),
                .i_block_mask              (block_fifo_mask),
                .i_block_frame_done        (block_linear_frame_done),
                .o_block_ready             (block_linear_ready),
                .o_all_currents_I          (neuron_currents),
                .o_all_currents_valid      (neuron_currents_valid)
            );
        end else begin : gen_dense_aer_fc
            assign aer_event_ready = dense_aer_event_ready;
            assign block_packer_event_ready = 1'b0;
            assign block_packer_block_valid = 1'b0;
            assign block_packer_block_id = {LP_BLOCK_AER_ID_WIDTH{1'b0}};
            assign block_packer_block_mask = {LP_BLOCK_AER_SIZE{1'b0}};
            assign block_packer_block_ready = 1'b0;
            assign block_packer_frame_done = 1'b0;
            assign block_fifo_valid = 1'b0;
            assign block_fifo_id = {LP_BLOCK_AER_ID_WIDTH{1'b0}};
            assign block_fifo_mask = {LP_BLOCK_AER_SIZE{1'b0}};
            assign block_fifo_empty = 1'b1;
            assign block_fifo_full = 1'b0;
            assign block_fifo_count = {LP_BLOCK_FIFO_COUNT_WIDTH{1'b0}};
            assign block_fifo_overflow = 1'b0;
            assign block_fifo_read_ready = 1'b0;
            assign block_linear_ready = 1'b0;
            assign block_linear_frame_done = 1'b0;

            aer_linear_layer #(
                .P_NUM_INPUT_EVENTS         (LP_NUM_CONV_FEATURES),
                .P_EVENT_ADDR_WIDTH         (LP_CONV_AER_ADDR_WIDTH),
                .P_WEIGHT_BIT_WIDTH         (P_WEIGHT_BIT_WIDTH),
                .P_NEURON_VALUE_TOTAL_BITS  (P_NEURON_VALUE_TOTAL_BITS),
                .P_NEURON_VALUE_FRAC_BITS   (P_NEURON_VALUE_FRAC_BITS),
                .P_BRAM_DATA_WIDTH          (P_WEIGHT_BRAM_DATA_WIDTH),
                .P_BRAM_ADDR_WIDTH          ($clog2(P_WEIGHT_BRAM_EFFECTIVE_DEPTH)),
                .P_BRAM_READ_LATENCY        (2),
                .P_NUM_OUTPUT_NEURONS       (P_NUM_OUTPUT_NEURONS)
            ) u_aer_linear_layer (
                .clk                    (clk),
                .rst_n                  (rst_n),
                .i_start                (conv_lif_actual_enable_r),
                .i_event_valid          (aer_event_valid),
                .i_event_addr           (aer_event_addr),
                .i_event_frame_done     (aer_event_frame_done),
                .o_event_ready          (dense_aer_event_ready),
                .o_all_currents_I       (neuron_currents),
                .o_all_currents_valid   (neuron_currents_valid)
            );
        end
    endgenerate

    /*
     * Block-Mask 路径的 frame_done 等待标志。
     * packer 输出本时间步结束后，等待 block FIFO 排空，再通知 block_aer_linear_layer 收尾。
     */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            block_frame_done_pending_r <= 1'b0;
        end else begin
            if (conv_lif_actual_enable_r) begin
                block_frame_done_pending_r <= 1'b0;
            end else if (block_packer_frame_done) begin
                block_frame_done_pending_r <= 1'b1;
            end else if (block_linear_frame_done && block_linear_ready) begin
                block_frame_done_pending_r <= 1'b0;
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lif_layer_enable_pending_r <= 1'b0;
            lif_layer_actual_enable_r <= 1'b0;
        end else begin
            lif_layer_actual_enable_r <= 1'b0;
            if (cu_lif_layer_en) begin
                lif_layer_enable_pending_r <= 1'b1;
            end
            if (lif_layer_enable_pending_r && neuron_currents_valid) begin
                lif_layer_actual_enable_r <= 1'b1;
                lif_layer_enable_pending_r <= 1'b0;
            end
        end
    end

    lif_neuron_layer #(
        .P_NUM_OUTPUT_NEURONS       (P_NUM_OUTPUT_NEURONS),
        .P_NEURON_VALUE_TOTAL_BITS  (P_NEURON_VALUE_TOTAL_BITS),
        .P_NEURON_VALUE_FRAC_BITS   (P_NEURON_VALUE_FRAC_BITS)
    ) u_lif_neuron_layer (
        .clk                    (clk),
        .rst_n                  (sample_rst_n_w),
        .i_enable_layer         (lif_layer_actual_enable_r),
        .i_all_currents_I       (neuron_currents),
        .o_all_spikes_out       (lif_output_spikes),
        .o_all_spikes_valid     (lif_spikes_valid)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            output_logic_accum_pending_r <= 1'b0;
            output_logic_actual_accum_en_r <= 1'b0;
        end else begin
            output_logic_actual_accum_en_r <= 1'b0;
            if (cu_output_logic_accum_en) begin
                output_logic_accum_pending_r <= 1'b1;
            end
            if (output_logic_accum_pending_r && lif_spikes_valid) begin
                output_logic_actual_accum_en_r <= 1'b1;
                output_logic_accum_pending_r <= 1'b0;
            end
        end
    end

    output_logic #(
        .P_NUM_OUTPUT_NEURONS (P_NUM_OUTPUT_NEURONS),
        .P_T_MAX              (P_T_MAX)
    ) u_output_logic (
        .clk                         (clk),
        .rst_n                       (sample_rst_n_w),
        .i_accum_en                  (output_logic_actual_accum_en_r),
        .i_decision_en               (cu_output_logic_decision_en),
        .i_current_time_step         (cu_current_time_step_t),
        .i_lif_spike_vector          (lif_output_spikes),
        .o_predicted_label           (o_predicted_label),
        .o_max_spike_count           (output_max_spike_count),
        .o_second_max_spike_count    (output_second_max_spike_count),
        .o_prediction_valid          (output_prediction_valid),
        .o_early_stop                (output_early_stop)
    );

    assign o_perf_valid = cu_global_processing_done;
    assign perf_aer_event_accept_w = aer_event_valid && aer_event_ready;

    /*
     * 卷积阶段周期统计。
     * 用于评估未来双缓存跨时间步流水时，conv(t+1) 理论上能隐藏多少周期。
     */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            perf_conv_active_r <= 1'b0;
            perf_current_conv_cycles_r <= 32'd0;
            o_perf_last_conv_cycles <= 32'd0;
            o_perf_total_conv_cycles <= 32'd0;
        end else begin
            if (i_start_new_image_processing) begin
                perf_conv_active_r <= 1'b0;
                perf_current_conv_cycles_r <= 32'd0;
                o_perf_last_conv_cycles <= 32'd0;
                o_perf_total_conv_cycles <= 32'd0;
            end else if (conv_layer_actual_start_r && conv_current_buffer_valid) begin
                perf_conv_active_r <= 1'b0;
                perf_current_conv_cycles_r <= 32'd0;
                o_perf_last_conv_cycles <= 32'd1;
                o_perf_total_conv_cycles <= o_perf_total_conv_cycles + 32'd1;
            end else if (conv_layer_actual_start_r) begin
                perf_conv_active_r <= 1'b1;
                perf_current_conv_cycles_r <= 32'd1;
            end else if (perf_conv_active_r && conv_current_buffer_valid) begin
                perf_conv_active_r <= 1'b0;
                perf_current_conv_cycles_r <= 32'd0;
                o_perf_last_conv_cycles <= perf_current_conv_cycles_r;
                o_perf_total_conv_cycles <= o_perf_total_conv_cycles + perf_current_conv_cycles_r;
            end else if (perf_conv_active_r) begin
                perf_current_conv_cycles_r <= perf_current_conv_cycles_r + 32'd1;
            end
        end
    end

    /*
     * 卷积后 LIF 阶段周期统计。
     * 起点是后级真正拿到卷积缓存启动脉冲，终点是本时间步脉冲事件帧产生完成。
     */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            perf_conv_lif_active_r <= 1'b0;
            perf_current_conv_lif_cycles_r <= 32'd0;
            o_perf_last_conv_lif_cycles <= 32'd0;
            o_perf_total_conv_lif_cycles <= 32'd0;
        end else begin
            if (i_start_new_image_processing) begin
                perf_conv_lif_active_r <= 1'b0;
                perf_current_conv_lif_cycles_r <= 32'd0;
                o_perf_last_conv_lif_cycles <= 32'd0;
                o_perf_total_conv_lif_cycles <= 32'd0;
            end else if (conv_lif_actual_enable_r && conv_lif_spikes_valid) begin
                perf_conv_lif_active_r <= 1'b0;
                perf_current_conv_lif_cycles_r <= 32'd0;
                o_perf_last_conv_lif_cycles <= 32'd1;
                o_perf_total_conv_lif_cycles <= o_perf_total_conv_lif_cycles + 32'd1;
            end else if (conv_lif_actual_enable_r) begin
                perf_conv_lif_active_r <= 1'b1;
                perf_current_conv_lif_cycles_r <= 32'd1;
            end else if (perf_conv_lif_active_r && conv_lif_spikes_valid) begin
                perf_conv_lif_active_r <= 1'b0;
                perf_current_conv_lif_cycles_r <= 32'd0;
                o_perf_last_conv_lif_cycles <= perf_current_conv_lif_cycles_r;
                o_perf_total_conv_lif_cycles <= o_perf_total_conv_lif_cycles + perf_current_conv_lif_cycles_r;
            end else if (perf_conv_lif_active_r) begin
                perf_current_conv_lif_cycles_r <= perf_current_conv_lif_cycles_r + 32'd1;
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            perf_processing_active_r <= 1'b0;
            perf_aer_fc_active_r <= 1'b0;
            perf_current_aer_events_r <= 32'd0;
            perf_current_aer_fc_cycles_r <= 32'd0;
            o_perf_total_cycles <= 32'd0;
            o_perf_total_aer_events <= 32'd0;
            o_perf_last_aer_events <= 32'd0;
            o_perf_last_aer_fc_cycles <= 32'd0;
            o_perf_actual_time_steps <= 32'd0;
            o_perf_last_conv_lif_skip_count <= 32'd0;
            o_perf_last_conv_lif_update_count <= 32'd0;
            o_perf_total_conv_lif_skip_count <= 32'd0;
            o_perf_total_conv_lif_update_count <= 32'd0;
            o_perf_last_core_fifo_max_count <= 32'd0;
            o_perf_early_stop <= 1'b0;
        end else begin
            /*
             * 总处理周期：从顶层收到新图片启动脉冲开始计数，
             * 到控制单元给出全局完成信号为止。
             */
            if (i_start_new_image_processing) begin
                perf_processing_active_r <= 1'b1;
                o_perf_total_cycles <= 32'd0;
                o_perf_total_aer_events <= 32'd0;
                o_perf_actual_time_steps <= 32'd0;
                o_perf_last_conv_lif_skip_count <= 32'd0;
                o_perf_last_conv_lif_update_count <= 32'd0;
                o_perf_total_conv_lif_skip_count <= 32'd0;
                o_perf_total_conv_lif_update_count <= 32'd0;
                o_perf_last_core_fifo_max_count <= 32'd0;
                o_perf_early_stop <= 1'b0;
            end else if (cu_global_processing_done) begin
                perf_processing_active_r <= 1'b0;
            end

            if (output_logic_actual_accum_en_r) begin
                o_perf_actual_time_steps <= {{(32-$clog2(P_T_MAX)){1'b0}}, cu_current_time_step_t} + 32'd1;
                if (output_early_stop) begin
                    o_perf_early_stop <= 1'b1;
                end
            end

            if (perf_processing_active_r && !cu_global_processing_done) begin
                o_perf_total_cycles <= o_perf_total_cycles + 32'd1;
            end

            /*
             * AER 全连接层耗时：从 conv_lif_spikes_valid 启动 AER/FC 开始，
             * 到 neuron_currents_valid 输出本时间步全连接电流为止。
             */
            if (conv_lif_spikes_valid && neuron_currents_valid) begin
                perf_aer_fc_active_r <= 1'b0;
                o_perf_last_aer_fc_cycles <= 32'd1;
            end else if (conv_lif_spikes_valid) begin
                perf_aer_fc_active_r <= 1'b1;
                perf_current_aer_fc_cycles_r <= 32'd1;
            end else if (perf_aer_fc_active_r && neuron_currents_valid) begin
                perf_aer_fc_active_r <= 1'b0;
                o_perf_last_aer_fc_cycles <= perf_current_aer_fc_cycles_r;
            end else if (perf_aer_fc_active_r) begin
                perf_current_aer_fc_cycles_r <= perf_current_aer_fc_cycles_r + 32'd1;
            end

            /*
             * AER 事件数量：valid 和 ready 同时为 1 才说明一个事件真正被接收。
             * last 记录最近一个时间步，total 记录整张图片推理过程的总事件数。
             */
            if (conv_lif_actual_enable_r) begin
                perf_current_aer_events_r <= perf_aer_event_accept_w ? 32'd1 : 32'd0;
            end else if (perf_aer_event_accept_w) begin
                perf_current_aer_events_r <= perf_current_aer_events_r + 32'd1;
            end

            if (perf_aer_event_accept_w) begin
                o_perf_total_aer_events <= o_perf_total_aer_events + 32'd1;
            end

            if (neuron_currents_valid) begin
                o_perf_last_aer_events <= perf_current_aer_events_r + (perf_aer_event_accept_w ? 32'd1 : 32'd0);
            end

            if (conv_lif_spikes_valid) begin
                o_perf_last_conv_lif_skip_count <= conv_lif_skip_count;
                o_perf_last_conv_lif_update_count <= conv_lif_update_count;
                o_perf_total_conv_lif_skip_count <= o_perf_total_conv_lif_skip_count + conv_lif_skip_count;
                o_perf_total_conv_lif_update_count <= o_perf_total_conv_lif_update_count + conv_lif_update_count;
                o_perf_last_core_fifo_max_count <= {{(32-LP_CORE_FIFO_COUNT_WIDTH){1'b0}}, conv_lif_core_fifo_max_count_w};
            end
        end
    end

endmodule
