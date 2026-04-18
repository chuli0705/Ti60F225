`timescale 1ns/1ps
//============================================================================
// ISP_GrayscaleSimple - 最简单的灰度转换模块
// 
// 用于验证串口控制和数据流是否正常
// 功能：grayscale_en=1时输出灰度图，=0时直接透传
//============================================================================

module ISP_GrayscaleSimple (
    input  wire        clk,
    input  wire        rst_n,
    
    // 控制信号 - 只有一个开关
    input  wire        grayscale_en,
    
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

    // 计算灰度值: Y = (77*R + 150*G + 29*B) >> 8
    wire [15:0] gray_sum;
    wire [7:0]  gray_value;
    
    assign gray_sum = in_r * 8'd77 + in_g * 8'd150 + in_b * 8'd29;
    assign gray_value = gray_sum[15:8];
    
    // 单级流水线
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
            
            if (grayscale_en) begin
                // 灰度模式：RGB都输出灰度值
                out_r <= gray_value;
                out_g <= gray_value;
                out_b <= gray_value;
            end
            else begin
                // 透传模式：原样输出
                out_r <= in_r;
                out_g <= in_g;
                out_b <= in_b;
            end
        end
    end

endmodule
