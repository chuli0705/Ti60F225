`timescale 1ns/1ps
//============================================================================
// ISP_DPC - 7像素窗口坏点校正模块
// 
// 针对问题：最宽5像素的坏点团
// 
// 原理：使用7像素窗口 [p0] [p1] [p2] [中心] [p4] [p5] [p6]
//       用最远端的p0和p6进行检测和替换
//       这样即使坏点团有5像素宽，p0和p6也能落在正常区域
//
// 检测条件：中心与p0、p6的差值都超过阈值且同向
// 替换策略：使用 (p0 + p6) / 2
//
// 资源消耗：约150 LUT，延迟4个时钟
//============================================================================

module ISP_DPC #(
    parameter IMG_WIDTH = 1280
)(
    input  wire        clk,
    input  wire        rst_n,
    
    // 控制信号
    input  wire        dpc_en,
    input  wire [7:0]  dpc_thresh,      // 检测阈值（建议32-50）
    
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
    // 7像素窗口: [p0] [p1] [p2] [p3-中心] [p4] [p5] [p6]
    // p6=in, p5=d1, p4=d2, p3=d3(中心), p2=d4, p1=d5, p0=d6
    //========================================================================
    
    // R通道延迟链
    reg [7:0] r_d1, r_d2, r_d3, r_d4, r_d5, r_d6;
    // G通道延迟链
    reg [7:0] g_d1, g_d2, g_d3, g_d4, g_d5, g_d6;
    // B通道延迟链
    reg [7:0] b_d1, b_d2, b_d3, b_d4, b_d5, b_d6;
    
    // 同步信号延迟
    reg [5:0] vsync_dly;
    reg [5:0] href_dly;
    
    // 移位寄存器
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            {r_d6, r_d5, r_d4, r_d3, r_d2, r_d1} <= 48'd0;
            {g_d6, g_d5, g_d4, g_d3, g_d2, g_d1} <= 48'd0;
            {b_d6, b_d5, b_d4, b_d3, b_d2, b_d1} <= 48'd0;
            vsync_dly <= 6'd0;
            href_dly  <= 6'd0;
        end
        else begin
            // in -> d1 -> d2 -> d3 -> d4 -> d5 -> d6
            r_d6 <= r_d5; r_d5 <= r_d4; r_d4 <= r_d3; r_d3 <= r_d2; r_d2 <= r_d1; r_d1 <= in_r;
            g_d6 <= g_d5; g_d5 <= g_d4; g_d4 <= g_d3; g_d3 <= g_d2; g_d2 <= g_d1; g_d1 <= in_g;
            b_d6 <= b_d5; b_d5 <= b_d4; b_d4 <= b_d3; b_d3 <= b_d2; b_d2 <= b_d1; b_d1 <= in_b;
            
            vsync_dly <= {vsync_dly[4:0], in_vsync};
            href_dly  <= {href_dly[4:0], in_href};
        end
    end
    
    // 窗口命名
    // p0=d6(最左), p3=d3(中心), p6=in(最右)
    wire [7:0] p0_r = r_d6, p3_r = r_d3, p6_r = in_r;
    wire [7:0] p0_g = g_d6, p3_g = g_d3, p6_g = in_g;
    wire [7:0] p0_b = b_d6, p3_b = b_d3, p6_b = in_b;
    
    //========================================================================
    // 坏点检测：
    // 条件1：两端(p0, p6)相似（说明两端是正常像素）
    // 条件2：中心与两端都差异大（说明中心是坏点）
    //========================================================================
    
    // 两端相似阈值（比检测阈值小）
    wire [7:0] similar_thresh = dpc_thresh >> 1;  // 阈值的一半
    
    // R通道
    wire signed [9:0] diff_r_ends = $signed({2'b0, p0_r}) - $signed({2'b0, p6_r});
    wire [8:0] abs_r_ends = diff_r_ends[9] ? -diff_r_ends : diff_r_ends;
    wire r_ends_similar = (abs_r_ends < similar_thresh);  // 两端相似
    
    wire signed [9:0] diff_r_l = $signed({2'b0, p3_r}) - $signed({2'b0, p0_r});
    wire signed [9:0] diff_r_r = $signed({2'b0, p3_r}) - $signed({2'b0, p6_r});
    wire [8:0] abs_r_l = diff_r_l[9] ? -diff_r_l : diff_r_l;
    wire [8:0] abs_r_r = diff_r_r[9] ? -diff_r_r : diff_r_r;
    wire r_center_diff = (abs_r_l > dpc_thresh) && (abs_r_r > dpc_thresh);  // 中心与两端都差异大
    
    wire bad_r = r_ends_similar && r_center_diff;
    
    // G通道
    wire signed [9:0] diff_g_ends = $signed({2'b0, p0_g}) - $signed({2'b0, p6_g});
    wire [8:0] abs_g_ends = diff_g_ends[9] ? -diff_g_ends : diff_g_ends;
    wire g_ends_similar = (abs_g_ends < similar_thresh);
    
    wire signed [9:0] diff_g_l = $signed({2'b0, p3_g}) - $signed({2'b0, p0_g});
    wire signed [9:0] diff_g_r = $signed({2'b0, p3_g}) - $signed({2'b0, p6_g});
    wire [8:0] abs_g_l = diff_g_l[9] ? -diff_g_l : diff_g_l;
    wire [8:0] abs_g_r = diff_g_r[9] ? -diff_g_r : diff_g_r;
    wire g_center_diff = (abs_g_l > dpc_thresh) && (abs_g_r > dpc_thresh);
    
    wire bad_g = g_ends_similar && g_center_diff;
    
    // B通道
    wire signed [9:0] diff_b_ends = $signed({2'b0, p0_b}) - $signed({2'b0, p6_b});
    wire [8:0] abs_b_ends = diff_b_ends[9] ? -diff_b_ends : diff_b_ends;
    wire b_ends_similar = (abs_b_ends < similar_thresh);
    
    wire signed [9:0] diff_b_l = $signed({2'b0, p3_b}) - $signed({2'b0, p0_b});
    wire signed [9:0] diff_b_r = $signed({2'b0, p3_b}) - $signed({2'b0, p6_b});
    wire [8:0] abs_b_l = diff_b_l[9] ? -diff_b_l : diff_b_l;
    wire [8:0] abs_b_r = diff_b_r[9] ? -diff_b_r : diff_b_r;
    wire b_center_diff = (abs_b_l > dpc_thresh) && (abs_b_r > dpc_thresh);
    
    wire bad_b = b_ends_similar && b_center_diff;
    
    //========================================================================
    // 替换值：两端平均
    //========================================================================
    wire [8:0] fix_r = ({1'b0, p0_r} + {1'b0, p6_r}) >> 1;
    wire [8:0] fix_g = ({1'b0, p0_g} + {1'b0, p6_g}) >> 1;
    wire [8:0] fix_b = ({1'b0, p0_b} + {1'b0, p6_b}) >> 1;
    
    //========================================================================
    // 输出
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
            out_vsync <= vsync_dly[3];
            out_href  <= href_dly[3];
            
            if (dpc_en) begin
                out_r <= bad_r ? fix_r[7:0] : p3_r;
                out_g <= bad_g ? fix_g[7:0] : p3_g;
                out_b <= bad_b ? fix_b[7:0] : p3_b;
            end
            else begin
                out_r <= p3_r;
                out_g <= p3_g;
                out_b <= p3_b;
            end
        end
    end

endmodule