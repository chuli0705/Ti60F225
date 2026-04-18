`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2025/10/02 20:20:54
// Design Name: 
// Module Name: WB_Gain_Calculator
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////


// ===================================================================
// 白平衡增益计算模块
// ===================================================================
module WB_Gain_Calculator (
    input               clk,
    input               rst_n,
    input               frame_end,      // 帧结束信号（VSync上升沿）
    input       [31:0]  sum_r,          // R通道累加值
    input       [31:0]  sum_gr,         // Gr通道累加值
    input       [31:0]  sum_gb,         // Gb通道累加值
    input       [31:0]  sum_b,          // B通道累加值
    input       [20:0]  pixel_count,    // 像素总数（可选）
    
    output reg  [15:0]  gain_r,         // R增益 Q8.8格式
    output reg  [15:0]  gain_b,         // B增益 Q8.8格式
    output reg          gain_valid      // 增益计算完成标志
);

// 灰度世界法参数
localparam K = 16'h8000;  // Q8.8格式的128 (128 << 8)

// 中间计算信号
reg [31:0] sum_g;
reg [31:0] avg_r, avg_gr, avg_gb, avg_b, avg_g;
reg [31:0] gray_world_target;

// 计算状态机
reg [2:0] calc_state;
localparam IDLE     = 3'b000;
localparam CALC_AVG = 3'b001;
localparam CALC_GAIN = 3'b010;
localparam DONE     = 3'b011;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        sum_g <= 0;
        avg_r <= 0; avg_gr <= 0; avg_gb <= 0; avg_b <= 0; avg_g <= 0;
        gray_world_target <= 0;
        gain_r <= 16'h0100;  // 默认增益1.0
        gain_b <= 16'h0100;
        gain_valid <= 0;
        calc_state <= IDLE;
    end else begin
        case (calc_state)
            IDLE: begin
                gain_valid <= 0;
                if (frame_end && pixel_count != 0) begin
                    sum_g <= sum_gr + sum_gb;
                    calc_state <= CALC_AVG;
                end
            end
            
            CALC_AVG: begin
                // 计算各通道平均值（避免使用除法器）
                avg_r  <= sum_r  >> 10;  // 近似除以像素数（假设1024像素/行）
                avg_gr <= sum_gr >> 10;
                avg_gb <= sum_gb >> 10;
                avg_b  <= sum_b  >> 10;
                avg_g  <= sum_g  >> 11;  // G通道平均值（Gr+Gb）/2
                
                // 灰度世界目标值：G通道平均值
                gray_world_target <= avg_g << 8;  // 转换为Q8.8格式
                calc_state <= CALC_GAIN;
            end
            
            CALC_GAIN: begin
                // 计算R和B通道增益（使用近似除法）
                if (avg_r != 0) begin
                    gain_r <= (gray_world_target / avg_r) > 16'h3FF ? 16'h3FF : 
                             (gray_world_target / avg_r);  // 限制最大增益4.0
                end else begin
                    gain_r <= 16'h0100;  // 防除零
                end
                
                if (avg_b != 0) begin
                    gain_b <= (gray_world_target / avg_b) > 16'h3FF ? 16'h3FF : 
                             (gray_world_target / avg_b);
                end else begin
                    gain_b <= 16'h0100;
                end
                
                calc_state <= DONE;
            end
            
            DONE: begin
                gain_valid <= 1;
                calc_state <= IDLE;
            end
        endcase
    end
end

endmodule