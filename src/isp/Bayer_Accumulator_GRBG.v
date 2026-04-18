`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: F��XC��
// 
// Create Date: 2025/10/02 19:46:05
// Design Name: 
// Module Name: Bayer_Accumulator_GRBG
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


module Bayer_Accumulator_GRBG (
    input               clk,           // w_csi_rx_clk
    input               rst_n,         // rstn_sys
    input       [63:0]  csi_data,      // w_csi_rx_data
    input               pixel_valid,   // w_csi_rx_dvalid
    input               frame_vsync,   // w_csi_rx_vsync0
    
    // ���м���������Ҫ������ϵͳ�л�ȡ��
    input       [10:0]  row_cnt,       // �м�����
    input       [10:0]  col_cnt,       // �м�����
    
    output reg  [31:0]  sum_r,         // ��ɫͨ���ۼ�
    output reg  [31:0]  sum_gr,        // Gr��ɫ�ۼ�
    output reg  [31:0]  sum_gb,        // Gb��ɫ�ۼ�  
    output reg  [31:0]  sum_b,         // ��ɫͨ���ۼ�
    output reg  [20:0]  pixel_count    // ���ؼ�����
);

// GRBG���������ж�
wire [1:0] pixel_type;
assign pixel_type = {row_cnt[0], col_cnt[0]}; // ��������λ����λ��

always @(posedge clk or negedge rst_n) begin
    if (~rst_n) begin
        {sum_r, sum_gr, sum_gb, sum_b} <= 0;
        pixel_count <= 0;
    end else if (~frame_vsync) begin
        // ֡��ʼ������ͳ��
        {sum_r, sum_gr, sum_gb, sum_b} <= 0;
        pixel_count <= 0;
    end else if (pixel_valid && frame_vsync) begin
        pixel_count <= pixel_count + 1;
        
        case (pixel_type)
            2'b00: begin // (0,0) - Gr����
                sum_gr <= sum_gr + csi_data[9:2];
            end
            2'b01: begin // (0,1) - R����
                sum_r <= sum_r + csi_data[19:12]; 
            end
            2'b10: begin // (1,0) - B����
                sum_b <= sum_b + csi_data[29:22];
            end
            2'b11: begin // (1,1) - Gb����
                sum_gb <= sum_gb + csi_data[39:32];
            end
        endcase
    end
end

//// Gͨ���ܺͣ�Gr + Gb��
//wire [31:0] sum_g = sum_gr + sum_gb;

endmodule
