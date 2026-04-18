`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2025/10/02 20:21:57
// Design Name: 
// Module Name: WB_Correction_GRBG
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
// ��ƽ��У��ģ�飨GRBGר�ã�
// ===================================================================
module WB_Correction_GRBG (
    input               clk,
    input               rst_n,
    input       [63:0]  bayer_in,      // ԭʼBayer����
    input       [10:0]  row_cnt,       // �к�
    input       [10:0]  col_cnt,       // �к�
    input       [15:0]  gain_r,        // R���� Q8.8
    input       [15:0]  gain_b,        // B���� Q8.8
    input               gain_valid,   // ������Ч�ź�
    input               pixel_valid,
    
    output reg  [63:0]  bayer_out,    // У����Bayer����
    output reg          pixel_valid_out
);

// ���������жϣ�GRBGģʽ��
wire [1:0] pixel_type;
assign pixel_type = {row_cnt[0], col_cnt[0]};  // {����ż, ����ż}

// ���м������ź�����Ϊ reg ����
reg [31:0] r_corrected;
reg [31:0] b_corrected;

// ����Ӧ���߼�
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        bayer_out <= 0;
        pixel_valid_out <= 0;
    end else begin
        pixel_valid_out <= pixel_valid && gain_valid;
        
        if (pixel_valid && gain_valid) begin
            case (pixel_type)
                2'b00: begin // (0,0) - Gr���� - ������
                    bayer_out[9:2]   <= bayer_in[9:2];    // Gr
                    bayer_out[19:12] <= bayer_in[19:12];  // R�����ڣ�
                    bayer_out[29:22] <= bayer_in[29:22];  // B�����ڣ�
                    bayer_out[39:32] <= bayer_in[39:32];  // Gb�����ڣ�
                end
                
                2'b01: begin // (0,1) - R���� - Ӧ�ú�ɫ����
                    // �� reg �������и�ֵ
                    r_corrected = (bayer_in[19:12] * gain_r) >> 8; // ʹ��������ֵ����������ֵ����
                    bayer_out[19:12] <= (r_corrected > 255) ? 8'hFF : r_corrected[7:0];
                    
                    // ����ͨ�����ֲ���
                    bayer_out[9:2]   <= bayer_in[9:2];    // Gr
                    bayer_out[29:22] <= bayer_in[29:22];  // B
                    bayer_out[39:32] <= bayer_in[39:32];  // Gb
                end
                
                2'b10: begin // (1,0) - B���� - Ӧ����ɫ����
                    // Bͨ������У��
                    b_corrected = (bayer_in[29:22] * gain_b) >> 8;
                    bayer_out[29:22] <= (b_corrected > 255) ? 8'hFF : b_corrected[7:0];
                    
                    // ����ͨ�����ֲ���
                    bayer_out[9:2]   <= bayer_in[9:2];    // Gr
                    bayer_out[19:12] <= bayer_in[19:12];  // R
                    bayer_out[39:32] <= bayer_in[39:32];  // Gb
                end
                
                2'b11: begin // (1,1) - Gb���� - ������
                    bayer_out[9:2]   <= bayer_in[9:2];    // Gr
                    bayer_out[19:12] <= bayer_in[19:12];  // R
                    bayer_out[29:22] <= bayer_in[29:22];  // B
                    bayer_out[39:32] <= bayer_in[39:32];  // Gb
                end
            endcase
        end else begin
            bayer_out <= bayer_in;  // ������Чʱֱͨ
        end
    end
end

endmodule
