// ae_a2020_shutter_only.v  —— 只改 A2020 的 SHUTTER0(0x3048..0x304A)
// 宁拙勿巧：无 $signed、无除法、控制状态机简单可测
`default_nettype none

module ae_min #(
  parameter integer FRAME_LENGTH_LINES = 20'd1988,  // 按你的模式同步修改
  parameter integer SAMPLE_SHIFT       = 2,          // 采样抽点：2=>每4个像素取1
  parameter integer TARGET_10B         = 10'd184,    // 期望平均亮度(10bit量纲)
  parameter integer DEADBAND_10B       = 10'd16,     // 容差(10bit量纲)
  parameter integer STEP_LINES         = 16,         // 每帧调整步长(行)
  parameter integer BLACK_LEVEL        = 10'd64      // 输入信号的黑电平，RAW10时可设0
)(
  input  wire        rst_n,
  input  wire        config_clk,           // 与 I2C 控制同域
  input  wire        i2c_config_done,      // 初始化完成后才能写
  input  wire        frame_end,            // 每帧一个脉冲
  input  wire        pix_valid,            // 像素有效
  input  wire [9:0]  pix_data,             // 建议接RAW10；若ISP输出，需按量纲设置TARGET/BLACK_LEVEL

  output reg  [23:0] config_data,          // {addr[15:8], addr[7:0], data}
  output reg         config_data_valid
);

  // ===== 累加平均（无除法比较） =====
  // 采样计数器（2^SAMPLE_SHIFT 次取一次）
  reg [SAMPLE_SHIFT-1:0] sample_cnt;
  wire sample_fire = pix_valid && (sample_cnt == {SAMPLE_SHIFT{1'b1}});
  always @(posedge config_clk or negedge rst_n) begin
    if (!rst_n) sample_cnt <= {SAMPLE_SHIFT{1'b0}};
    else if (pix_valid) sample_cnt <= sample_cnt + 1'b1;
    else sample_cnt <= {SAMPLE_SHIFT{1'b0}};
  end

  // 扣黑电平
  wire [9:0] pix_sub = (pix_data > BLACK_LEVEL) ? (pix_data - BLACK_LEVEL[9:0]) : 10'd0;

  // 累加和与样本数
  reg [31:0] sum_luma;   // 宽一些，避免溢出
  reg [19:0] cnt_luma;   // 足够大即可
  always @(posedge config_clk or negedge rst_n) begin
    if (!rst_n) begin
      sum_luma <= 32'd0;
      cnt_luma <= 20'd0;
    end else if (sample_fire) begin
      sum_luma <= sum_luma + pix_sub;
      cnt_luma <= cnt_luma + 1'b1;
    end else if (frame_end) begin
      // 新帧开始时清零
      sum_luma <= 32'd0;
      cnt_luma <= 20'd0;
    end
  end

  // ===== 曝光时间寄存器（单位：行） =====
  localparam [19:0] SHUTTER_MIN = 20'd8;
  // 最大 = FRAME_LENGTH-4
  wire [19:0] shutter_max = FRAME_LENGTH_LINES - 20'd4;

  reg  [19:0] shutter;     // 当前目标快门
  wire [19:0] shutter_even = {shutter[19:1], 1'b0}; // 偶数约束

  // ===== 决策：无除法，比较 sum_luma 与 target*count =====
  // 计算 TARGET_EFF = max(TARGET_10B - BLACK_LEVEL, 0)
  wire [10:0] target_eff = (TARGET_10B > BLACK_LEVEL) ? (TARGET_10B - BLACK_LEVEL) : 11'd0;
  wire [10:0] deadband   = DEADBAND_10B[10:0];

  // 乘法交叉比较：sum_luma ? target_eff * cnt_luma
  // 注：综合会推 DSP 乘法器；若资源非常吃紧，可把 SAMPLE_SHIFT 调大以降宽
  wire [31:0] target_mul_cnt   = cnt_luma * target_eff;              // 约 20b*11b => 31b
  wire [31:0] deadband_mul_cnt = cnt_luma * deadband;                // 约 20b*11b => 31b

  // too_dark: sum + deadband < target
  wire too_dark = (sum_luma + deadband_mul_cnt < target_mul_cnt);
  // too_bright: sum > target + deadband
  wire too_bright = (sum_luma > target_mul_cnt + deadband_mul_cnt);

  // ===== 在帧末决策，单步调整 =====
  always @(posedge config_clk or negedge rst_n) begin
    if (!rst_n) begin
      shutter <= FRAME_LENGTH_LINES >> 1; // 先取半帧，安全起步
    end else if (frame_end && i2c_config_done) begin
      if (too_dark) begin
        // 变亮：加快门
        if (shutter + STEP_LINES >= shutter_max) shutter <= shutter_max;
        else                                     shutter <= shutter + STEP_LINES;
      end else if (too_bright) begin
        // 变暗：减快门
        if (shutter <= SHUTTER_MIN + STEP_LINES) shutter <= SHUTTER_MIN;
        else                                     shutter <= shutter - STEP_LINES;
      end
      // 若在死区内则不动
    end
  end

  // ===== I2C 写状态机：只写 0x3048/0x3049/0x304A =====
  localparam [2:0] S_IDLE=3'd0, S_W0=3'd1, S_W1=3'd2, S_W2=3'd3, S_DONE=3'd4;
  reg [2:0] st;
  reg [19:0] shadow_shutter;   // 帧末锁存的目标值（偶数&夹紧）
  wire [19:0] shutter_clamped =
      (shutter_even < SHUTTER_MIN) ? SHUTTER_MIN :
      (shutter_even > shutter_max) ? shutter_max : shutter_even;

  // 在 frame_end 锁存一份，随后发 3 次写
  always @(posedge config_clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= S_IDLE;
      shadow_shutter <= 20'd0;
      config_data <= 24'd0;
      config_data_valid <= 1'b0;
    end else begin
      config_data_valid <= 1'b0;

      case (st)
        S_IDLE: begin
          if (frame_end && i2c_config_done) begin
            shadow_shutter <= shutter_clamped;
            st <= S_W0;
          end
        end

        // 低字节 -> 0x3048
        S_W0: begin
          config_data       <= {8'h30, 8'h48, shadow_shutter[7:0]};
          config_data_valid <= 1'b1;
          st <= S_W1;
        end

        // 中字节 -> 0x3049
        S_W1: begin
          config_data       <= {8'h30, 8'h49, shadow_shutter[15:8]};
          config_data_valid <= 1'b1;
          st <= S_W2;
        end

        // 高字节低 4 位 -> 0x304A
        S_W2: begin
          config_data       <= {8'h30, 8'h4A, {4'b0000, shadow_shutter[19:16]}};
          config_data_valid <= 1'b1;
          st <= S_DONE;
        end

        S_DONE: begin
          // 等待下一帧
          if (!frame_end) st <= S_IDLE;
        end

        default: st <= S_IDLE;
      endcase
    end
  end

endmodule

`default_nettype wire
