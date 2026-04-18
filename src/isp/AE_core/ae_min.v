// ================================================
// ae_min.v  (Auto Exposure - mean based, A2020)
// 修订：移除过程块内声明；采用掩码抽样；双级指针同步
// - RAW10 均值AE，仅写 SHUTTER0(0x3048~0x304A)
// - SHUTTER0 偶数，范围 [8, FRAME_LENGTH-4]
// - iic_done=1 后，通过异步FIFO推送3条I2C写
// ================================================
`timescale 1ns/1ps

module ae_min #
(
    // === Sensor timing ===
    parameter [19:0] FRAME_LENGTH       = 20'd1988,
    parameter [19:0] SHUTTER0_INIT      = 20'd200,

    // === AE targets ===
    parameter [9:0]  TARGET_MEAN        = 10'd192,    // 目标均值(10bit)
    parameter [9:0]  HYST               = 10'd12,      // 死区

    // === P 控制步进 ===
    parameter        KP_SHIFT           = 2,          // step = |err| << KP_SHIFT
    parameter [19:0] MIN_SHUTTER0       = 20'd8,
    parameter [19:0] MAX_SHUTTER0_GUARD = 20'd4,

    // === 抽样（降资源）===
    parameter integer COL_SKIP_LOG2     = 2,          // 每2^N列取1
    parameter integer LINE_SKIP_LOG2    = 2           // 每2^N行取1
)
(
    // ===== 像素域 =====
    input               pixel_clk,
    input               rst_n,
    input               in_vsync,
    input               in_hsync,
    input               in_de,
    input       [9:0]   in_raw10,

    // ===== I2C/配置域 =====
    input               config_clk,
    input               iic_done,
    output  reg [23:0]  config_data,        // {REG16, DATA8}
    output  reg         config_data_valid
);

    // ---------------------------------
    // 常量 / 掩码
    // ---------------------------------
    localparam [15:0] COL_MASK = (COL_SKIP_LOG2==0) ? 16'd0 : ((16'd1<<COL_SKIP_LOG2)-16'd1);
    localparam [15:0] LINE_MASK= (LINE_SKIP_LOG2==0) ? 16'd0 : ((16'd1<<LINE_SKIP_LOG2)-16'd1);
    wire [5:0] div_shift = COL_SKIP_LOG2 + LINE_SKIP_LOG2;

    // ---------------------------------
    // 1) 像素域：抽样 + 累加
    // ---------------------------------
    reg [15:0] col_cnt;
    reg [15:0] line_cnt;
    reg        de_d, vs_d;
    wire       vs_rise;

    always @(posedge pixel_clk or negedge rst_n) begin
        if(!rst_n) vs_d <= 1'b0;
        else       vs_d <= in_vsync;
    end
    assign vs_rise = (in_vsync & ~vs_d);

    always @(posedge pixel_clk or negedge rst_n) begin
        if(!rst_n) begin
            col_cnt  <= 16'd0;
            line_cnt <= 16'd0;
            de_d     <= 1'b0;
        end else begin
            de_d <= in_de;
            if(vs_rise) begin
                col_cnt  <= 16'd0;
                line_cnt <= 16'd0;
            end else if(in_hsync && ~de_d && in_de) begin
                // 行起始（上一拍de=0，这拍de=1）
                col_cnt  <= 16'd0;
                line_cnt <= line_cnt + 16'd1;
            end else if(in_de) begin
                col_cnt  <= col_cnt + 16'd1;
            end
        end
    end

    wire col_sample = ((col_cnt  & COL_MASK)  == 16'd0);
    wire lin_sample = ((line_cnt & LINE_MASK) == 16'd0);
    wire take_sample= in_de & col_sample & lin_sample;

    reg [31:0] sum_pix;
    reg [19:0] samp_cnt;
    reg        in_frame;

    always @(posedge pixel_clk or negedge rst_n) begin
        if(!rst_n) begin
            in_frame <= 1'b0;
            sum_pix  <= 32'd0;
            samp_cnt <= 20'd0;
        end else begin
            if(vs_rise) begin
                in_frame <= 1'b1;
                sum_pix  <= 32'd0;
                samp_cnt <= 20'd0;
            end else if(in_frame) begin
                if(take_sample) begin
                    sum_pix  <= sum_pix + {22'd0, in_raw10};
                    samp_cnt <= samp_cnt + 20'd1;
                end
            end
        end
    end

    // 帧均值锁存
    reg [9:0]  mean_value;
    reg        mean_valid;

    always @(posedge pixel_clk or negedge rst_n) begin
        if(!rst_n) begin
            mean_value <= 10'd0;
            mean_valid <= 1'b0;
        end else begin
            if(vs_rise) begin
                if(samp_cnt != 0)
                    mean_value <= (sum_pix >> div_shift);
                mean_valid <= 1'b1;
            end else begin
                mean_valid <= 1'b0;
            end
        end
    end

    // ---------------------------------
    // 2) AE 控制（像素域）
    // ---------------------------------
    reg [19:0] shutter0_reg;
    reg        need_update;

    // 将过程内使用的临时量统一提前声明
    reg [9:0]  diff;
    reg [19:0] step;
    reg [9:0]  diff2;
    reg [19:0] step2;

    // 夹位 + 偶数
    function [19:0] clamp_even;
        input [19:0] val_in;
        reg   [19:0] v;
        begin
            v = val_in;
            if(v < MIN_SHUTTER0) v = MIN_SHUTTER0;
            if(v > (FRAME_LENGTH - MAX_SHUTTER0_GUARD)) v = FRAME_LENGTH - MAX_SHUTTER0_GUARD;
            v[0] = 1'b0;
            clamp_even = v;
        end
    endfunction

    always @(posedge pixel_clk or negedge rst_n) begin
        if(!rst_n) begin
            shutter0_reg <= clamp_even(SHUTTER0_INIT);
            need_update  <= 1'b0;
            diff <= 10'd0; step <= 20'd0; diff2 <= 10'd0; step2 <= 20'd0;
        end else if(mean_valid) begin
            if( (mean_value + HYST) < TARGET_MEAN ) begin
                // 偏暗 -> 降低 SHUTTER0（变亮）
                diff <= TARGET_MEAN - mean_value;
                step <= {10'd0, diff} << KP_SHIFT;
                if(step == 0) step <= 20'd2;     // 最小偶数步
                shutter0_reg <= clamp_even(shutter0_reg - step);
                need_update  <= 1'b1;
            end else if( mean_value > (TARGET_MEAN + HYST) ) begin
                // 偏亮 -> 增加 SHUTTER0（变暗）
                diff2 <= mean_value - TARGET_MEAN;
                step2 <= {10'd0, diff2} << KP_SHIFT;
                if(step2 == 0) step2 <= 20'd2;
                shutter0_reg <= clamp_even(shutter0_reg + step2);
                need_update  <= 1'b1;
            end else begin
                need_update <= 1'b0;
            end
        end
    end

    // ---------------------------------
    // 3) 像素域 -> 配置域：异步 FIFO（24bit）
    //    推送顺序：
    //      {16'h3048, SHUTTER0[7:0]}
    //      {16'h3049, SHUTTER0[15:8]}
    //      {16'h304A, {4'b0,SHUTTER0[19:16]}}
    // ---------------------------------
    localparam FIFO_AW = 4; // 深度 16
    reg [23:0] fifo_mem [0:(1<<FIFO_AW)-1];

    // 指针（写域/读域二进制 & 灰码）
    reg [FIFO_AW:0] wr_ptr_bin, rd_ptr_bin;
    reg [FIFO_AW:0] wr_ptr_gray_w, rd_ptr_gray_r;

    // 跨域同步（双级）
    reg [FIFO_AW:0] rd_ptr_gray_wsync1, rd_ptr_gray_wsync2; // 读指针 -> 写域
    reg [FIFO_AW:0] wr_ptr_gray_rsync1, wr_ptr_gray_rsync2; // 写指针 -> 读域

    // bin<->gray
    function [FIFO_AW:0] bin2gray; input [FIFO_AW:0] b; begin bin2gray = (b >> 1) ^ b; end endfunction
    function [FIFO_AW:0] gray2bin; input [FIFO_AW:0] g; integer i; begin
        gray2bin[FIFO_AW] = g[FIFO_AW];
        for(i=FIFO_AW-1;i>=0;i=i-1) gray2bin[i] = gray2bin[i+1] ^ g[i];
    end endfunction

    // 写侧状态机
    reg [1:0] push_state; // 0空闲,1写byte0,2写byte1,3写byte2

    // 写侧（像素时钟）
    wire [FIFO_AW:0] rd_ptr_bin_wr = gray2bin(rd_ptr_gray_wsync2);
    wire fifo_full  = ( ( (wr_ptr_bin[FIFO_AW]   != rd_ptr_bin_wr[FIFO_AW]) &&
                          (wr_ptr_bin[FIFO_AW-1] != rd_ptr_bin_wr[FIFO_AW-1]) &&
                          (wr_ptr_bin[FIFO_AW-2:0] == rd_ptr_bin_wr[FIFO_AW-2:0]) ) );

    always @(posedge pixel_clk or negedge rst_n) begin
        if(!rst_n) begin
            wr_ptr_bin         <= { (FIFO_AW+1){1'b0} };
            wr_ptr_gray_w      <= { (FIFO_AW+1){1'b0} };
            rd_ptr_gray_wsync1 <= { (FIFO_AW+1){1'b0} };
            rd_ptr_gray_wsync2 <= { (FIFO_AW+1){1'b0} };
            push_state         <= 2'd0;
        end else begin
            // 同步读指针到写域
            rd_ptr_gray_wsync1 <= rd_ptr_gray_r;
            rd_ptr_gray_wsync2 <= rd_ptr_gray_wsync1;

            if(push_state == 2'd0) begin
                if(need_update && iic_done && ~fifo_full) begin
                    fifo_mem[wr_ptr_bin[FIFO_AW-1:0]] <= {16'h3048, shutter0_reg[7:0]};
                    wr_ptr_bin    <= wr_ptr_bin + {{FIFO_AW{1'b0}},1'b1};
                    wr_ptr_gray_w <= bin2gray(wr_ptr_bin + {{FIFO_AW{1'b0}},1'b1});
                    push_state    <= 2'd1;
                end
            end else if(push_state == 2'd1) begin
                if(~fifo_full) begin
                    fifo_mem[wr_ptr_bin[FIFO_AW-1:0]] <= {16'h3049, shutter0_reg[15:8]};
                    wr_ptr_bin    <= wr_ptr_bin + {{FIFO_AW{1'b0}},1'b1};
                    wr_ptr_gray_w <= bin2gray(wr_ptr_bin + {{FIFO_AW{1'b0}},1'b1});
                    push_state    <= 2'd2;
                end
            end else if(push_state == 2'd2) begin
                if(~fifo_full) begin
                    fifo_mem[wr_ptr_bin[FIFO_AW-1:0]] <= {16'h304A, {4'd0, shutter0_reg[19:16]}};
                    wr_ptr_bin    <= wr_ptr_bin + {{FIFO_AW{1'b0}},1'b1};
                    wr_ptr_gray_w <= bin2gray(wr_ptr_bin + {{FIFO_AW{1'b0}},1'b1});
                    push_state    <= 2'd0;
                end
            end
        end
    end

    // 读侧（config_clk）
    wire [FIFO_AW:0] wr_ptr_bin_rd = gray2bin(wr_ptr_gray_rsync2);
    wire fifo_empty = (wr_ptr_bin_rd == rd_ptr_bin);

    always @(posedge config_clk or negedge rst_n) begin
        if(!rst_n) begin
            rd_ptr_bin         <= { (FIFO_AW+1){1'b0} };
            rd_ptr_gray_r      <= { (FIFO_AW+1){1'b0} };
            wr_ptr_gray_rsync1 <= { (FIFO_AW+1){1'b0} };
            wr_ptr_gray_rsync2 <= { (FIFO_AW+1){1'b0} };
            config_data        <= 24'd0;
            config_data_valid  <= 1'b0;
        end else begin
            // 同步写指针到读域
            wr_ptr_gray_rsync1 <= wr_ptr_gray_w;
            wr_ptr_gray_rsync2 <= wr_ptr_gray_rsync1;

            if(~fifo_empty) begin
                config_data       <= fifo_mem[rd_ptr_bin[FIFO_AW-1:0]];
                config_data_valid <= 1'b1;
                rd_ptr_bin        <= rd_ptr_bin + {{FIFO_AW{1'b0}},1'b1};
                rd_ptr_gray_r     <= bin2gray(rd_ptr_bin + {{FIFO_AW{1'b0}},1'b1});
            end else begin
                config_data_valid <= 1'b0;
            end
        end
    end

endmodule
