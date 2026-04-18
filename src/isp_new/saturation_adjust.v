`timescale 1ns/1ps
//============================================================================
// Saturation_Adjust - 饱和度调节模块（修正版）
// 
// 修复内容：
//   1. 修正默认饱和度计算公式
//   2. 优化符号扩展逻辑
//   3. 改进限幅算法
//
// 算法：线性插值法
//   Gray = 0.299R + 0.587G + 0.114B
//   R' = Gray + (R - Gray) * (saturation_val / 128.0)
//   当 saturation_val = 128 时，R' = R (保持原样)
//
// 参数范围：
//   saturation_val = 0   -> 完全去饱和（灰度图）
//   saturation_val = 128 -> 原始饱和度（1.0x，默认）**不改变画面**
//   saturation_val = 255 -> 最大饱和度（约2.0x）
//
// 延迟：3 周期
//============================================================================

module Saturation_Adjust (
    input  wire        clk,
    input  wire        rst_n,
    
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
    output reg  [7:0]  out_b,
    
    // 饱和度控制
    input  wire [7:0]  saturation_val  // 0-255, 128=1.0x
);

    //========================================================================
    // 第1级流水线：计算灰度值
    //========================================================================
    reg        stage1_vsync;
    reg        stage1_href;
    reg [7:0]  stage1_r;
    reg [7:0]  stage1_g;
    reg [7:0]  stage1_b;
    reg [15:0] stage1_gray_raw;
    reg [7:0]  stage1_gray;
    
    // 灰度系数：0.299, 0.587, 0.114
    // 定点表示：77/256, 150/256, 29/256
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stage1_vsync    <= 1'b0;
            stage1_href     <= 1'b0;
            stage1_r        <= 8'd0;
            stage1_g        <= 8'd0;
            stage1_b        <= 8'd0;
            stage1_gray_raw <= 16'd0;
            stage1_gray     <= 8'd0;
        end
        else begin
            stage1_vsync <= in_vsync;
            stage1_href  <= in_href;
            stage1_r     <= in_r;
            stage1_g     <= in_g;
            stage1_b     <= in_b;
            
            // Gray = (77*R + 150*G + 29*B) >> 8
            stage1_gray_raw <= (77 * in_r) + (150 * in_g) + (29 * in_b);
            stage1_gray     <= stage1_gray_raw[15:8];  // 提前准备好供下一级使用
        end
    end
    
    //========================================================================
    // 第2级流水线：计算差值和调节量
    //========================================================================
    reg         stage2_vsync;
    reg         stage2_href;
    reg  [7:0]  stage2_r;
    reg  [7:0]  stage2_g;
    reg  [7:0]  stage2_b;
    reg  [7:0]  stage2_gray;
    reg signed [16:0] stage2_adjust_r;  // 扩展到17位有符号数
    reg signed [16:0] stage2_adjust_g;
    reg signed [16:0] stage2_adjust_b;
    
    wire signed [8:0] diff_r = {1'b0, stage1_r} - {1'b0, stage1_gray};
    wire signed [8:0] diff_g = {1'b0, stage1_g} - {1'b0, stage1_gray};
    wire signed [8:0] diff_b = {1'b0, stage1_b} - {1'b0, stage1_gray};
    
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stage2_vsync    <= 1'b0;
            stage2_href     <= 1'b0;
            stage2_r        <= 8'd0;
            stage2_g        <= 8'd0;
            stage2_b        <= 8'd0;
            stage2_gray     <= 8'd0;
            stage2_adjust_r <= 17'd0;
            stage2_adjust_g <= 17'd0;
            stage2_adjust_b <= 17'd0;
        end
        else begin
            stage2_vsync <= stage1_vsync;
            stage2_href  <= stage1_href;
            stage2_r     <= stage1_r;
            stage2_g     <= stage1_g;
            stage2_b     <= stage1_b;
            stage2_gray  <= stage1_gray;
            
            // 计算调节量：(R - Gray) * saturation_val / 128
            // 使用右移7位实现除以128
            stage2_adjust_r <= (diff_r * $signed({1'b0, saturation_val})) >>> 7;
            stage2_adjust_g <= (diff_g * $signed({1'b0, saturation_val})) >>> 7;
            stage2_adjust_b <= (diff_b * $signed({1'b0, saturation_val})) >>> 7;
        end
    end
    
    //========================================================================
    // 第3级流水线：应用调节量并限幅
    //========================================================================
    reg signed [16:0] temp_r, temp_g, temp_b;
    
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_vsync <= 1'b0;
            out_href  <= 1'b0;
            out_r     <= 8'd0;
            out_g     <= 8'd0;
            out_b     <= 8'd0;
        end
        else begin
            out_vsync <= stage2_vsync;
            out_href  <= stage2_href;
            
            // R' = Gray + adjust
            temp_r = {9'd0, stage2_gray} + stage2_adjust_r;
            temp_g = {9'd0, stage2_gray} + stage2_adjust_g;
            temp_b = {9'd0, stage2_gray} + stage2_adjust_b;
            
            // 饱和限幅到 0-255
            if (temp_r < 0)
                out_r <= 8'd0;
            else if (temp_r > 255)
                out_r <= 8'd255;
            else
                out_r <= temp_r[7:0];
                
            if (temp_g < 0)
                out_g <= 8'd0;
            else if (temp_g > 255)
                out_g <= 8'd255;
            else
                out_g <= temp_g[7:0];
                
            if (temp_b < 0)
                out_b <= 8'd0;
            else if (temp_b > 255)
                out_b <= 8'd255;
            else
                out_b <= temp_b[7:0];
        end
    end

endmodule