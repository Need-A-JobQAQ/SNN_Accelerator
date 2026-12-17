// 四个读口使用不同地址，逐点验证有效位和未写地址的逻辑零值。
task read_frame;
    input integer frame_index;
    integer address_index, channel_index, address_value, bit_index;
    reg signed [25:0] expected_value;
    begin
        wait (read_ready);
        @(negedge clk); read_start = 1;
        @(negedge clk); read_start = 0;
        if (!read_busy || read_sel !== (frame_index%2)) $fatal(1,"bank order frame=%0d",frame_index);
        for (channel_index=0; channel_index<4; channel_index=channel_index+1)
            for (address_index=0; address_index<256; address_index=address_index+1) begin
                bit_index=channel_index*256+address_index;
                if (bitmap[bit_index] !== (golden_pool[frame_index*1024+bit_index] != 0))
                    $fatal(1,"bitmap frame=%0d bit=%0d",frame_index,bit_index);
            end
        for (address_index=0; address_index<256; address_index=address_index+1) begin
            @(negedge clk);
            if (address_index%11==0) begin
                rd_en=0;
                repeat(2) @(negedge clk);
            end
            for (channel_index=0; channel_index<4; channel_index=channel_index+1) begin
                case(channel_index)
                    0: address_value=address_index;
                    1: address_value=255-address_index;
                    2: address_value=(address_index+37)%256;
                    3: address_value=(address_index*73)%256;
                endcase
                rd_addr[(3-channel_index)*8 +:8]=address_value;
            end
            rd_en=4'b1111;
            @(posedge clk); #1;
            if (rd_valid !== 4'b1111) $fatal(1,"read latency");
            for (channel_index=0; channel_index<4; channel_index=channel_index+1) begin
                address_value=rd_addr[(3-channel_index)*8 +:8];
                expected_value=golden_pool[frame_index*1024+channel_index*256+address_value];
                if ($signed(rd_data[(3-channel_index)*26 +:26]) !== expected_value)
                    $fatal(1,"RAM frame=%0d ch=%0d addr=%0d expected=%0d actual=%0d",
                           frame_index,channel_index,address_value,expected_value,
                           $signed(rd_data[(3-channel_index)*26 +:26]));
                if (expected_value==0) zero_reads=zero_reads+1;
                if (expected_value<0) negative_reads=negative_reads+1;
            end
        end
        @(negedge clk); rd_en=0;
        repeat(3) @(negedge clk);
        release_read=1;
        @(negedge clk); release_read=0;
        $display("READ_PASS frame=%0d",frame_index);
    end
endtask
