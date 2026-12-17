module conv_current_pingpong_buffer_4ch #(
    parameter P_DATA_WIDTH = 26
) (
    input wire clk,
    input wire rst_n,
    input wire i_flush,
    input wire i_write_start,
    output wire o_write_ready,
    output reg o_write_busy,
    input wire [3:0] i_current_wr_en,
    input wire [7:0] i_current_wr_addr,
    input wire [4*P_DATA_WIDTH-1:0] i_current_wr_data,
    input wire i_current_wr_done,
    input wire i_read_start,
    output wire o_read_ready,
    output reg o_read_busy,
    input wire i_release_read_buffer,
    input wire [3:0] i_current_rd_en,
    input wire [31:0] i_current_rd_addr,
    output wire [4*P_DATA_WIDTH-1:0] o_current_rd_data,
    output reg [3:0] o_current_rd_valid,
    output wire [1023:0] o_current_valid_bitmap,
    output wire [1:0] o_buffer_valid_bits,
    output wire o_write_buffer_sel,
    output wire o_read_buffer_sel
);
    // 沿用原缓存的RAM/bitmap分工：每次开始写只清有效位，不清整幅RAM。
    reg write_sel_reg;
    reg read_sel_reg;
    reg next_read_sel_reg;
    reg [1:0] buffer_valid_reg;
    reg [1023:0] valid_bitmap_reg [0:1];
    reg [3:0] read_bank_reg;
    reg [3:0] read_has_current_reg;
    wire next_write_sel_w = ~write_sel_reg;
    wire write_start_w = i_write_start && o_write_ready;
    wire read_start_w = i_read_start && o_read_ready;
    wire [P_DATA_WIDTH-1:0] ram_read_data [0:1][0:3];
    assign o_write_ready = !o_write_busy && !buffer_valid_reg[next_write_sel_w] && !i_flush;
    assign o_read_ready = !o_read_busy && buffer_valid_reg[next_read_sel_reg] && !i_flush;
    assign o_buffer_valid_bits = buffer_valid_reg;
    assign o_write_buffer_sel = write_sel_reg;
    assign o_read_buffer_sel = read_sel_reg;
    assign o_current_valid_bitmap = o_read_busy ? valid_bitmap_reg[read_sel_reg] : 1024'b0;
    genvar bank, channel;
    generate for (bank = 0; bank < 2; bank = bank + 1) begin : g_pingpong
        for (channel = 0; channel < 4; channel = channel + 1) begin : g_channel
            wire [7:0] local_read_addr_w = i_current_rd_addr[(3-channel)*8 +: 8];
            simple_dual_port_ram #(
                .P_DATA_WIDTH(P_DATA_WIDTH), .P_ADDR_WIDTH(8), .P_DEPTH(256)
            ) u_current_ram (
                .clk(clk),
                .i_write_en(o_write_busy && write_sel_reg == bank && i_current_wr_en[channel] && !i_flush),
                .i_write_addr(i_current_wr_addr),
                .i_write_data(i_current_wr_data[(3-channel)*P_DATA_WIDTH +: P_DATA_WIDTH]),
                .i_read_en(o_read_busy && read_sel_reg == bank && i_current_rd_en[channel] && !i_flush &&
                           valid_bitmap_reg[bank][channel*256+local_read_addr_w]),
                .i_read_addr(local_read_addr_w), .o_read_data(ram_read_data[bank][channel])
            );
        end
    end endgenerate
    generate for (channel = 0; channel < 4; channel = channel + 1) begin : g_read_mux
        assign o_current_rd_data[(3-channel)*P_DATA_WIDTH +: P_DATA_WIDTH] =
            read_has_current_reg[channel] ? ram_read_data[read_bank_reg[channel]][channel] : {P_DATA_WIDTH{1'b0}};
    end endgenerate

    integer write_ch;
    integer read_ch;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            write_sel_reg <= 1'b1;
            read_sel_reg <= 1'b0;
            next_read_sel_reg <= 1'b0;
            o_write_busy <= 1'b0;
            o_read_busy <= 1'b0;
            buffer_valid_reg <= 2'b0;
            valid_bitmap_reg[0] <= 1024'b0;
            valid_bitmap_reg[1] <= 1024'b0;
        end else if (i_flush) begin
            write_sel_reg <= 1'b1;
            read_sel_reg <= 1'b0;
            next_read_sel_reg <= 1'b0;
            o_write_busy <= 1'b0;
            o_read_busy <= 1'b0;
            buffer_valid_reg <= 2'b0;
            valid_bitmap_reg[0] <= 1024'b0;
            valid_bitmap_reg[1] <= 1024'b0;
        end else begin
            if (write_start_w) begin
                write_sel_reg <= next_write_sel_w;
                valid_bitmap_reg[next_write_sel_w] <= 1024'b0;
                o_write_busy <= 1'b1;
            end
            if (o_write_busy) begin
                for (write_ch = 0; write_ch < 4; write_ch = write_ch + 1) begin
                    if (i_current_wr_en[write_ch])
                        valid_bitmap_reg[write_sel_reg][write_ch*256+i_current_wr_addr] <= 1'b1;
                end
                if (i_current_wr_done) begin
                    buffer_valid_reg[write_sel_reg] <= 1'b1;
                    o_write_busy <= 1'b0;
                end
            end
            if (read_start_w) begin
                read_sel_reg <= next_read_sel_reg;
                o_read_busy <= 1'b1;
            end
            if (o_read_busy && i_release_read_buffer) begin
                buffer_valid_reg[read_sel_reg] <= 1'b0;
                next_read_sel_reg <= ~read_sel_reg;
                o_read_busy <= 1'b0;
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            o_current_rd_valid <= 4'b0;
            read_has_current_reg <= 4'b0;
            read_bank_reg <= 4'b0;
        end else if (i_flush) begin
            o_current_rd_valid <= 4'b0;
            read_has_current_reg <= 4'b0;
        end else begin
            o_current_rd_valid <= i_current_rd_en & {4{o_read_busy}};
            for (read_ch = 0; read_ch < 4; read_ch = read_ch + 1) begin
                if (o_read_busy && i_current_rd_en[read_ch]) begin
                    read_bank_reg[read_ch] <= read_sel_reg;
                    read_has_current_reg[read_ch] <= valid_bitmap_reg[read_sel_reg][read_ch*256 +
                        i_current_rd_addr[(3-read_ch)*8 +: 8]];
                end
            end
        end
    end
endmodule
