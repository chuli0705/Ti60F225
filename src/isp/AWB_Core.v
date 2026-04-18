// ============================================================================
// AWB_Core.v  ——  Gray World 自动白平衡核心
// - 逐帧统计、下一帧生效
// - 整帧统计（1280x720 亦可扩展）
// - 两拍像素流水线；out_* 已对齐
// - Gray World(T=(R+G+B)/3) 或 以G为锚(T=G) 可选
// - IIR 平滑 + 增益夹限 + 饱和保护
// - 帧级串行无符号除法器（移位-减法法），每通道16拍
// ============================================================================

module AWB_Core #(
    parameter integer W  = 8,          // 输入像素位宽
    parameter integer Q  = 8,          // 增益小数位 Q8.8
    parameter         VSYNC_ACTIVE_HIGH = 1'b1, // 帧内高电平
    parameter integer TARGET_MODE = 1,  // 1: T=(R+G+B)/3 (Gray World)；0: T=G (以G为锚)
    parameter         ANCHOR_G     = 0, // 0: R/G/B都算；1: G固定为1.0
    parameter integer ALPHA_SHIFT  = 4, // IIR α=1/16
    parameter [15:0]  GAIN_MIN_Q8_8 = 16'd128, // 0.5
    parameter [15:0]  GAIN_MAX_Q8_8 = 16'd330, // 2.5
    parameter         USE_THRESHOLD = 1'b0,
    parameter [7:0]   DARK_THR      = 8'd16,
    parameter [7:0]   SAT_THR       = 8'd248
)(
    input  wire                 clk,
    input  wire                 rst_n,

    // 去马赛克后的帧/行有效与RGB像素
    input  wire                 in_vsync,  // 帧内高
    input  wire                 in_href,   // 行内有效
    input  wire [W-1:0]         in_r,
    input  wire [W-1:0]         in_g,
    input  wire [W-1:0]         in_b,

    // 对齐后的输出（延迟两拍）
    output wire                 out_vsync,
    output wire                 out_href,
    output wire [W-1:0]         out_r,
    output wire [W-1:0]         out_g,
    output wire [W-1:0]         out_b,

    // 调试（可不接）
    output wire [15:0]          dbg_gain_r,
    output wire [15:0]          dbg_gain_g,
    output wire [15:0]          dbg_gain_b,
    output wire [31:0]          dbg_sum_r,
    output wire [31:0]          dbg_sum_g,
    output wire [31:0]          dbg_sum_b,
    output wire [19:0]          dbg_pix_cnt,
    output wire                 dbg_stats_valid
);


    // ----------------------------
    // 0) VSYNC 边沿（帧内/帧尾）
    // ----------------------------
    wire vs_in_frame = VSYNC_ACTIVE_HIGH ? in_vsync : ~in_vsync;
    reg  vs_d1, vs_d2;
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin vs_d1<=1'b0; vs_d2<=1'b0; end
        else begin vs_d1<=vs_in_frame; vs_d2<=vs_d1; end
    end
    wire frame_start = (~vs_d2) &  vs_d1; // 上升沿：进帧
    wire frame_end   =  vs_d2  & (~vs_d1);// 下降沿：出帧

    // ----------------------------
    // 1) 整帧统计（可选阈值剔除）
    // ----------------------------
    wire dark_reject = (in_r <= DARK_THR) | (in_g <= DARK_THR) | (in_b <= DARK_THR);
    wire sat_reject  = (in_r >= SAT_THR ) | (in_g >= SAT_THR ) | (in_b >= SAT_THR );
    wire use_pix     = in_href & (USE_THRESHOLD ? (~dark_reject & ~sat_reject) : 1'b1);

    reg [31:0] acc_r, acc_g, acc_b;
    reg [19:0] acc_cnt;

    reg [31:0] sum_r, sum_g, sum_b;
    reg [19:0] pix_cnt;
    reg        stats_valid;
    
    reg [15:0] cr, cg, cb;

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            acc_r<=0; acc_g<=0; acc_b<=0; acc_cnt<=0;
            sum_r<=0; sum_g<=0; sum_b<=0; pix_cnt<=0; stats_valid<=0;
        end else begin
            stats_valid <= 1'b0;

            if(frame_start) begin
                acc_r<=0; acc_g<=0; acc_b<=0; acc_cnt<=0;
            end 
            if(vs_in_frame && use_pix) begin
                acc_r   <= acc_r + in_r;
                acc_g   <= acc_g + in_g;
                acc_b   <= acc_b + in_b;
                acc_cnt <= acc_cnt + 1'b1;
            end

            if(frame_end) begin
                sum_r   <= acc_r;
                sum_g   <= acc_g;
                sum_b   <= acc_b;
                pix_cnt <= acc_cnt;
                stats_valid <= 1'b1;    // 一拍脉冲
            end
        end
    end

    assign dbg_sum_r = sum_r;
    assign dbg_sum_g = sum_g;
    assign dbg_sum_b = sum_b;
    assign dbg_pix_cnt = pix_cnt;
    assign dbg_stats_valid = stats_valid;
    

    // ----------------------------
    // 2) 增益计算（帧级），IIR 平滑 + 夹限
    //    Gray World: T_basis = sum_all, denom = 3*sumC
    //    Anchor G : T_basis = sum_g,   denom = sumC (C=R/B; G固定1.0)
    // ----------------------------
    localparam integer QUOT_BITS = 16;     // 输出Q8.8增益位宽
    localparam integer DIVD_BITS = 42;     // 被除数：T_basis<<Q
    localparam integer DIVS_BITS = 34;     // 除数：3*sumC 或 sumC

    // 当前生效的增益（Q8.8）
    reg [15:0] gain_r_q, gain_g_q, gain_b_q;

    // 目标（原始）增益（未平滑、未夹限）
    reg [15:0] raw_r_q, raw_g_q, raw_b_q;

    // 夹限函数
    function [15:0] clip_gain_q8_8;
        input [15:0] g;
        begin
            if (g < GAIN_MIN_Q8_8) clip_gain_q8_8 = GAIN_MIN_Q8_8;
            else if (g > GAIN_MAX_Q8_8) clip_gain_q8_8 = GAIN_MAX_Q8_8;
            else clip_gain_q8_8 = g;
        end
    endfunction

    function [15:0] iir_smooth;
        input [15:0] prev, target;
        reg   signed [16:0] diff_s;   // 改成有符号
        reg   signed [16:0] prev_s;
        reg   signed [16:0] res_s;
        begin
            if (ALPHA_SHIFT == 0) iir_smooth = target;
            else begin
                prev_s = {1'b0, prev};
                diff_s = $signed({1'b0, target}) - $signed({1'b0, prev}); // 有符号相减
                res_s  = prev_s + (diff_s >>> ALPHA_SHIFT);               // 算术右移 >>>
                // 返回时做一下安全夹限（一般不会越界，但更稳妥）
                if (res_s < 0)          iir_smooth = 16'd0;
                else if (res_s > 16'hFFFF) iir_smooth = 16'hFFFF;
                else                    iir_smooth = res_s[15:0];
            end
        end
    endfunction
    // 帧级除法控制器：顺序算 R -> (G) -> B
    // - dividend = (T_basis << Q)
    // - divisor  = (3*sumC) or sumC
    reg                  div_start;
    wire                 div_busy, div_valid;
    reg  [DIVD_BITS-1:0] div_dividend;
    reg  [DIVS_BITS-1:0] div_divisor;
    wire [QUOT_BITS-1:0] div_quot;

    // 组合计算 T_basis 与各通道除数
    reg [33:0] denom_r, denom_g, denom_b;      // 34bit足够
    reg [DIVD_BITS-1:0] t_basis_shift_q;                // T_basis << Q (40bit)

    // 状态机
    localparam S_IDLE  = 3'd0,
               S_R_SET = 3'd1, S_R_RUN = 3'd2,
               S_G_SET = 3'd3, S_G_RUN = 3'd4, // 仅当 ANCHOR_G==0 时用到
               S_B_SET = 3'd5, S_B_RUN = 3'd6,
               S_UPD   = 3'd7;
    reg [2:0] st, st_n;

    // 组合：准备基准
    wire [33:0] sum_all = {2'b00, sum_r} + {2'b00, sum_g} + {2'b00, sum_b}; // 34bit
    always @* begin
        if (TARGET_MODE==1) begin
            // Gray World: T = (sum_all)/(3)
            // 增益 = (T/avgC) = sum_all / (3*sumC)
            t_basis_shift_q = {sum_all, {Q{1'b0}}}; // (sum_all)<<Q
            denom_r = (sum_r==0) ? 34'd1 : (sum_r * 34'd3);
            denom_g = (sum_g==0) ? 34'd1 : (sum_g * 34'd3);
            denom_b = (sum_b==0) ? 34'd1 : (sum_b * 34'd3);
        end else begin
            // Anchor G: T = sum_g
            t_basis_shift_q = {{(DIVD_BITS-(32+Q)){1'b0}}, sum_g, {Q{1'b0}}}; // 42-(32+8)=2 个 0
            denom_r = (sum_r==0) ? 34'd1 : {2'b00, sum_r};
            denom_g = 34'd1; // 不用，G固定1.0
            denom_b = (sum_b==0) ? 34'd1 : {2'b00, sum_b};
        end
    end

    // 主状态机
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) st <= S_IDLE;
        else       st <= st_n;
    end

    always @* begin
      st_n = st;
      case (st)
        S_IDLE :  st_n = stats_valid ? S_R_SET : S_IDLE;

        S_R_SET:  st_n = (!div_busy) ? S_R_RUN : S_R_SET;
        S_R_RUN:  st_n =  div_valid  ? (ANCHOR_G ? S_B_SET : S_G_SET) : S_R_RUN;

        S_G_SET:  st_n = (!div_busy) ? S_G_RUN : S_G_SET;
        S_G_RUN:  st_n =  div_valid  ? S_B_SET  : S_G_RUN;

        S_B_SET:  st_n = (!div_busy) ? S_B_RUN : S_B_SET;
        S_B_RUN:  st_n =  div_valid  ? S_UPD   : S_B_RUN;

        S_UPD  :  st_n = S_IDLE;
      endcase
    end

    // 除法器驱动与结果采样
    always @(posedge clk or negedge rst_n) begin
      if(!rst_n) begin
        div_start <= 1'b0;
        div_dividend <= {DIVD_BITS{1'b0}};
        div_divisor  <= {DIVS_BITS{1'b0}};
        raw_r_q <= (1<<Q); raw_g_q <= (1<<Q); raw_b_q <= (1<<Q);
      end else begin
        div_start <= 1'b0;  // 默认拉低
        case (st)
          S_R_SET: if(!div_busy) begin
            div_dividend <= t_basis_shift_q;
            div_divisor  <= denom_r;
            div_start    <= 1'b1;
          end
          S_R_RUN: if (div_valid) raw_r_q <= div_quot;

          S_G_SET: if(!div_busy) begin
            div_dividend <= t_basis_shift_q;
            div_divisor  <= denom_g;
            div_start    <= 1'b1;
          end
          S_G_RUN: if (div_valid) raw_g_q <= div_quot;

          S_B_SET: if(!div_busy) begin
            div_dividend <= t_basis_shift_q;
            div_divisor  <= denom_b;
            div_start    <= 1'b1;
          end
          S_B_RUN: if (div_valid) raw_b_q <= div_quot;
        endcase

        if (ANCHOR_G) raw_g_q <= (1<<Q);
      end
    end

    // 除法器实例（串行，16拍/通道）
    UDiv_ShiftSub #(
        .DIVIDEND_BITS(DIVD_BITS),
        .DIVISOR_BITS (DIVS_BITS),
        .QUOT_BITS    (QUOT_BITS)
    ) u_div (
        .clk       (clk),
        .rst_n     (rst_n),
        .start     (div_start),
        .dividend  (div_dividend),
        .divisor   (div_divisor),
        .busy      (div_busy),
        .quotient  (div_quot),
        .valid     (div_valid)
    );

    // 平滑/夹限并更新“下一帧生效”的增益
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            gain_r_q <= (1<<Q);
            gain_g_q <= (1<<Q);
            gain_b_q <= (1<<Q);
        end else if (st==S_UPD) begin
            // 原始增益 -> 夹限
            // 额外保护：若统计像素过少，直接保持不变
            // 这里示例：像素过少门限为 1024，可按需修改
            if (pix_cnt > 20'd1024) begin
                // 夹限
                
                cr = clip_gain_q8_8(raw_r_q);
                cg = clip_gain_q8_8(raw_g_q);
                cb = clip_gain_q8_8(raw_b_q);
                // IIR 平滑
                gain_r_q <= iir_smooth(gain_r_q, cr);
                gain_g_q <= iir_smooth(gain_g_q, cg);
                gain_b_q <= iir_smooth(gain_b_q, cb);
            end
            // 否则保持上次增益
        end
    end

    assign dbg_gain_r = gain_r_q;
    assign dbg_gain_g = gain_g_q;
    assign dbg_gain_b = gain_b_q;

    // ----------------------------
    // 3) 两拍像素流水线应用增益（Q8.8，四舍五入）
    //    out_* = 饱和( (in_* * gain_*) >> Q )
    // ----------------------------
    reg vs_dly1, vs_dly2;
    reg hf_dly1, hf_dly2;

    reg [W-1:0]  r_s0, g_s0, b_s0;
    reg [W+15:0] mult_r_s1, mult_g_s1, mult_b_s1; // 8*16=24bit，给足位宽

    // stage0: 打拍输入与时序
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            vs_dly1<=1'b0; vs_dly2<=1'b0;
            hf_dly1<=1'b0; hf_dly2<=1'b0;
            r_s0<=0; g_s0<=0; b_s0<=0;
        end else begin
            vs_dly1 <= in_vsync;
            vs_dly2 <= vs_dly1;
            hf_dly1 <= in_href;
            hf_dly2 <= hf_dly1;

            r_s0 <= in_r;
            g_s0 <= in_g;
            b_s0 <= in_b;
        end
    end

    // stage1: 乘法并 +0.5 做四舍五入
    // 加 rounding: + (1<<(Q-1))
    wire [15:0] rnd = (Q==0) ? 16'd0 : (16'd1 << (Q-1));
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            mult_r_s1 <= 0; mult_g_s1 <= 0; mult_b_s1 <= 0;
        end else begin
            mult_r_s1 <= (r_s0 * gain_r_q) + rnd;
            mult_g_s1 <= (g_s0 * gain_g_q) + rnd;
            mult_b_s1 <= (b_s0 * gain_b_q) + rnd;
        end
    end
    

    // stage2: 右移 Q 位并饱和到 8bit
    // 饱和条件：移位后高字节非零 → 0xFF
    wire [15:0] sh_r = mult_r_s1 >> Q;
    wire [15:0] sh_g = mult_g_s1 >> Q;
    wire [15:0] sh_b = mult_b_s1 >> Q;

    reg [7:0] out_r_r, out_g_r, out_b_r;
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            out_r_r <= 0; out_g_r <= 0; out_b_r <= 0;
        end else begin
            out_r_r <= (|sh_r[15:8]) ? 8'hFF : sh_r[7:0];
            out_g_r <= (|sh_g[15:8]) ? 8'hFF : sh_g[7:0];
            out_b_r <= (|sh_b[15:8]) ? 8'hFF : sh_b[7:0];
        end
    end

    assign out_vsync = vs_dly2;
    assign out_href  = hf_dly2;
    assign out_r     = out_r_r;
    assign out_g     = out_g_r;
    assign out_b     = out_b_r;

endmodule