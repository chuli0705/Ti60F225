`timescale 1ns/1ps
//============================================================================
// UART_SimpleCtrl - 最简单的串口控制模块
// 
// 功能：接收串口数据，控制灰度开关
// 协议：
//   发送 0x01 -> 开启灰度
//   发送 0x00 -> 关闭灰度
//   其他值   -> 保持不变
// 
// 回复：收到什么就回复什么（保持你原来的回环功能用于调试）
//============================================================================

module UART_SimpleCtrl (
    input  wire        clk,
    input  wire        rst_n,
    
    // UART接收接口
    input  wire [7:0]  uart_rx_data,
    input  wire        uart_rx_flag,
    
    // 控制输出
    output reg         grayscale_en,
    
    // 用于回环的输出（保持原有调试功能）
    output reg  [7:0]  uart_tx_data,
    output reg         uart_tx_en
);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            grayscale_en <= 1'b0;  // 默认关闭灰度
            uart_tx_data <= 8'd0;
            uart_tx_en   <= 1'b0;
        end
        else begin
            uart_tx_en <= 1'b0;  // 默认不发送
            
            if (uart_rx_flag) begin
                // 回环：收到什么回复什么
                uart_tx_data <= uart_rx_data;
                uart_tx_en   <= 1'b1;
                
                // 根据接收值控制灰度开关
                case (uart_rx_data)
                    8'h00: grayscale_en <= 1'b0;  // 关闭灰度
                    8'h01: grayscale_en <= 1'b1;  // 开启灰度
                    // 其他值不改变状态
                endcase
            end
        end
    end

endmodule
