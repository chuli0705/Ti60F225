`timescale 1ns/1ps
//============================================================================
// ISP_Contrast - 简单的对比度调节模块
// 
// 功能：调节图像对比度
// 原理：out = (in - 128) * contrast_val / 128 + 128
//
// 参数说明：
//   contrast_val = 128  -> 1.0x 对比度，无变化
//   contrast_val = 192  -> 1.5x 对比度，增强
//   contrast_val = 255  -> 2.0x 对比度，强增强
//   contrast_val = 64   -> 0.5x 对比度，降低
//   contrast_val = 0    -> 0x   对比度，全灰(128)
//
// 串口测试命令 (假设CMD=0x04):
//   发送 04 80 -> 1.0x 无变化
//   发送 04 C0 -> 1.5x 增强对比
//   发送 04 40 -> 0.5x 降低对比
//============================================================================

module ISP_Contrast (
    input  wire        clk,
    input  wire        rst_n,
    
    // 控制信号
    input  wire [7:0]  contrast_val,    // 对比度值 (128=1.0x)
    
    // 输入视频流
    input  wire        in_vsync,
    input  wire        in_href,
    input  wire [7:0]  in_r,
    input  wire [7:0]  in_g,
    input  wire [7:0]  in_b,
    
    // 输出视频流
    output reg         out_vsync,
    output reg         out_href,
    output reg  [7:0]  out_r,
    output reg  [7:0]  out_g,
    output reg  [7:0]  out_b
);

    //========================================================================
    // 对比度计算
    // 公式: out = (in - 128) * contrast_val / 128 + 128
    //========================================================================
    
    // 第一步：将输入减去128，得到有符号值 (-128 ~ +127)
    wire signed [8:0] r_centered = {1'b0, in_r} - 9'sd128;
    wire signed [8:0] g_centered = {1'b0, in_g} - 9'sd128;
    wire signed [8:0] b_centered = {1'b0, in_b} - 9'sd128;
    
    // 第二步：乘以对比度系数
    wire signed [17:0] r_mult = r_centered * $signed({1'b0, contrast_val});
    wire signed [17:0] g_mult = g_centered * $signed({1'b0, contrast_val});
    wire signed [17:0] b_mult = b_centered * $signed({1'b0, contrast_val});
    
    // 第三步：除以128（右移7位）并加回128
    wire signed [10:0] r_result = (r_mult >>> 7) + 11'sd128;
    wire signed [10:0] g_result = (g_mult >>> 7) + 11'sd128;
    wire signed [10:0] b_result = (b_mult >>> 7) + 11'sd128;
    
    //========================================================================
    // 饱和钳位函数
    //========================================================================
    function [7:0] clamp;
        input signed [10:0] val;
        begin
            if (val < 0)
                clamp = 8'd0;
            else if (val > 255)
                clamp = 8'd255;
            else
                clamp = val[7:0];
        end
    endfunction
    
    //========================================================================
    // 单级流水线输出
    //========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_vsync <= 1'b0;
            out_href  <= 1'b0;
            out_r     <= 8'd0;
            out_g     <= 8'd0;
            out_b     <= 8'd0;
        end
        else begin
            out_vsync <= in_vsync;
            out_href  <= in_href;
            out_r     <= clamp(r_result);
            out_g     <= clamp(g_result);
            out_b     <= clamp(b_result);
        end
    end

endmodule
