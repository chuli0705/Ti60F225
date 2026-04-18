// ============================================================================
// CCM_Lite3x3.v  ——  极简 3x3 颜色矩阵（CCM）
// - 面向 8bit RGB 的轻量后处理，适合接在 AWB 之后，用于微调去偏色
// - 系数为有符号定点 Qn.SHIFT（默认 Q4.8，即 SHIFT=8）
// - 1 级流水（输入打一拍 → 乘加/四舍五入/右移/饱和 → 输出打一拍）
// - 带 per-channel 偏置（同样 Q 格式），可用于微小黑电平/白点偏移
// - 综合友好；如需更高频率，可自行再加一级寄存器
// ----------------------------------------------------------------------------
// 快速上手：
//  1) 先用默认 identity 系数（不改变颜色），确认链路正确；
//  2) 若整体偏绿，尝试下面“轻压绿”的示例系数；
//  3) 观察灰阶/肤色，自行在 ±0.02~0.08 的范围内微调对角/旁侧项。
// ----------------------------------------------------------------------------
// 推荐起步（轻压绿，Q4.8 → 乘以 256 取整）：
//   R' =  1.06 R + (-0.03) G + (-0.03) B   →  {271,  -8,  -8}
//   G' = (-0.03)R +   0.96 G +   0.07 B    →  { -8, 246,  18}
//   B' = (-0.03)R + (-0.03) G +   1.06 B   →  { -8,  -8, 271}
// 把下方参数 M00..M22 改成上面数值即可。
// ============================================================================


/*************************************************************************

 * Name:        [F(X)]
 * Project:     []
 * Email:       [your@email.com]
 * Description: [What this file does]
 *
 * (\\_/)
 * ( o.o )
 * (")_(")
 *
 * <—— Little Bunny says:
 * "Code gently and hop happily!" 🐇💻
 *
 *************************************************************************/

module CCM_Lite3x3 #(
  parameter integer W     = 8,    // 像素位宽（8bit）
  parameter integer CW    = 12,   // 系数位宽（Q4.8 → 12bit 有符号）
  parameter integer SHIFT = 8,    // 小数位数（Q4.8 → 8）
  // 缺省：单位矩阵（不改变颜色）
  parameter signed [CW-1:0] M00 = 12'sd256,
  parameter signed [CW-1:0] M01 = 12'sd0,
  parameter signed [CW-1:0] M02 = 12'sd0,
  parameter signed [CW-1:0] M10 = 12'sd0,
  parameter signed [CW-1:0] M11 = 12'sd256,
  parameter signed [CW-1:0] M12 = 12'sd0,
  parameter signed [CW-1:0] M20 = 12'sd0,
  parameter signed [CW-1:0] M21 = 12'sd0,
  parameter signed [CW-1:0] M22 = 12'sd256,
  // 偏置（同样 Q 格式），通常为 0
  parameter signed [CW-1:0] BIAS_R = 12'sd0,
  parameter signed [CW-1:0] BIAS_G = 12'sd0,
  parameter signed [CW-1:0] BIAS_B = 12'sd0
)(
  input  wire         clk,
  input  wire         rst_n,
  input  wire         in_vsync,
  input  wire         in_de,      // 行内/像素有效（接 AWB 的 out_href）
  input  wire [W-1:0] in_r,
  input  wire [W-1:0] in_g,
  input  wire [W-1:0] in_b,
  output reg          out_vsync,
  output reg          out_de,
  output reg  [W-1:0] out_r,
  output reg  [W-1:0] out_g,
  output reg  [W-1:0] out_b
);
  // 乘法结果位宽：W+CW，三项求和再留冗余
  localparam integer MW = W + CW;  // 单项乘积位宽
  localparam integer SW = MW + 2;  // 三项求和位宽（保守）
  localparam integer OW = SW + 2;  // 加偏置/四舍五入后位宽

  // ========== stage0：打一拍输入 ==========
  reg vs0, de0;  reg [W-1:0] r0, g0, b0;
  always @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      vs0 <= 1'b0; de0 <= 1'b0; r0 <= 0; g0 <= 0; b0 <= 0;
    end else begin
      vs0 <= in_vsync;  de0 <= in_de;
      r0  <= in_r;      g0  <= in_g;     b0  <= in_b;
    end
  end

  // ========== stage1：乘加 + 偏置 + 四舍五入 + 右移 + 饱和 ==========
  // 并行乘法
  wire signed [MW-1:0] r00 = $signed({1'b0,r0}) * $signed(M00);
  wire signed [MW-1:0] r01 = $signed({1'b0,g0}) * $signed(M01);
  wire signed [MW-1:0] r02 = $signed({1'b0,b0}) * $signed(M02);
  wire signed [MW-1:0] g10 = $signed({1'b0,r0}) * $signed(M10);
  wire signed [MW-1:0] g11 = $signed({1'b0,g0}) * $signed(M11);
  wire signed [MW-1:0] g12 = $signed({1'b0,b0}) * $signed(M12);
  wire signed [MW-1:0] b20 = $signed({1'b0,r0}) * $signed(M20);
  wire signed [MW-1:0] b21 = $signed({1'b0,g0}) * $signed(M21);
  wire signed [MW-1:0] b22 = $signed({1'b0,b0}) * $signed(M22);

  // 求和
  wire signed [SW-1:0] sum_r = $signed(r00) + $signed(r01) + $signed(r02);
  wire signed [SW-1:0] sum_g = $signed(g10) + $signed(g11) + $signed(g12);
  wire signed [SW-1:0] sum_b = $signed(b20) + $signed(b21) + $signed(b22);

  // 扩位 + 偏置 + 四舍五入
  wire signed [OW-1:0] ROUND = (SHIFT==0) ? {OW{1'b0}} : ($signed(1) <<< (SHIFT-1));
  wire signed [OW-1:0] acc_r = $signed({{(OW-SW){sum_r[SW-1]}}, sum_r}) + $signed(BIAS_R) + ROUND;
  wire signed [OW-1:0] acc_g = $signed({{(OW-SW){sum_g[SW-1]}}, sum_g}) + $signed(BIAS_G) + ROUND;
  wire signed [OW-1:0] acc_b = $signed({{(OW-SW){sum_b[SW-1]}}, sum_b}) + $signed(BIAS_B) + ROUND;

  // 右移回整数域
  wire signed [OW-1:0] sh_r = (SHIFT==0) ? acc_r : (acc_r >>> SHIFT);
  wire signed [OW-1:0] sh_g = (SHIFT==0) ? acc_g : (acc_g >>> SHIFT);
  wire signed [OW-1:0] sh_b = (SHIFT==0) ? acc_b : (acc_b >>> SHIFT);

  // 饱和到 0..255
  function [7:0] sat8;
    input signed [OW-1:0] x;
    begin
      if (x < 0)            sat8 = 8'd0;
      else if (|x[OW-1:8])  sat8 = 8'hFF;  // 超 8bit 即夹到 0xFF
      else                  sat8 = x[7:0];
    end
  endfunction

  // 输出打一拍
  always @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      out_vsync <= 1'b0; out_de <= 1'b0; out_r <= 0; out_g <= 0; out_b <= 0;
    end else begin
      out_vsync <= vs0; out_de <= de0;
      out_r <= sat8(sh_r);  out_g <= sat8(sh_g);  out_b <= sat8(sh_b);
    end
  end

endmodule

// ============================================================================
// 使用示例（接在 AWB_Core 之后）：
// ----------------------------------------------------------------------------
// wire        awb_vs, awb_de;    // AWB 输出的 vsync/href
// wire [7:0]  awb_r, awb_g, awb_b;
// wire        ccm_vs, ccm_de;    // CCM 输出的 vsync/de
// wire [7:0]  ccm_r, ccm_g, ccm_b;
//
// // 1) 先用 identity 验证链路
// CCM_Lite3x3 #(
//   .W(8), .CW(12), .SHIFT(8)
// ) u_ccm_identity (
//   .clk(clk_pix), .rst_n(rstn_pix),
//   .in_vsync(awb_vs), .in_de(awb_de), .in_r(awb_r), .in_g(awb_g), .in_b(awb_b),
//   .out_vsync(ccm_vs), .out_de(ccm_de), .out_r(ccm_r), .out_g(ccm_g), .out_b(ccm_b)
// );
//
// // 2) 若整体偏绿，再切换到“轻压绿”的系数：
// //   .M00(12'sd271), .M01(12'sd-8),  .M02(12'sd-8),
// //   .M10(12'sd-8),  .M11(12'sd246), .M12(12'sd18),
// //   .M20(12'sd-8),  .M21(12'sd-8),  .M22(12'sd271)
// // 也可少量加入 BIAS_* 做微偏移（例如 +1 ≈ +1/256）
// ============================================================================
