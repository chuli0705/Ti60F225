`timescale 1ns/1ps
//============================================================================
// RGB_Gaussian_Filter - RGB三通道高斯滤波器
//
// 功能：
//   - 对RGB三通道分别进行5×5高斯滤波
//   - 支持开关控制（旁路模式）
//   - 边缘像素自动保持原值
//   - 降噪能力强，边缘保持好
//
// 参数：
//   IMG_WIDTH  - 图像宽度
//   IMG_HEIGHT - 图像高度
//
// 控制：
//   gaussian_filter_en = 1: 使能滤波
//   gaussian_filter_en = 0: 旁路模式（直接透传中心像素）
//
// 延迟：
//   约4行 + 5个时钟周期（固定）
//
// 特性：
//   - 5×5窗口，平滑能力强
//   - 高斯权重，边缘保持好
//   - 降噪效果比3×3均值滤波明显得多
//============================================================================

module RGB_Gaussian_Filter #(
    parameter IMG_WIDTH  = 1280,
    parameter IMG_HEIGHT = 720
)(
    input  wire        clk,
    input  wire        rst_n,
    
    // 控制信号
    input  wire        gaussian_filter_en,      // 高斯滤波器使能
    
    // 输入视频流
    input  wire        in_vsync,
    input  wire        in_href,
    input  wire [7:0]  in_r,
    input  wire [7:0]  in_g,
    input  wire [7:0]  in_b,
    
    // 输出视频流
    output wire        out_vsync,
    output wire        out_href,
    output wire [7:0]  out_r,
    output wire [7:0]  out_g,
    output wire [7:0]  out_b
);

    //========================================================================
    // R通道高斯滤波
    //========================================================================
    wire        r_filt_vsync;
    wire        r_filt_href;
    wire [7:0]  r_filt_data;
    
    gaussian_filter_proc_ctrl #(
        .IMG_HDISP(IMG_WIDTH),
        .IMG_VDISP(IMG_HEIGHT)
    ) u_r_filter (
        .clk            (clk),
        .rst_n          (rst_n),
        .filter_en      (gaussian_filter_en),
        
        .per_img_vsync  (in_vsync),
        .per_img_href   (in_href),
        .per_img_gray   (in_r),
        
        .post_img_vsync (r_filt_vsync),
        .post_img_href  (r_filt_href),
        .post_img_gray  (r_filt_data)
    );
    
    //========================================================================
    // G通道高斯滤波
    //========================================================================
    wire        g_filt_vsync;
    wire        g_filt_href;
    wire [7:0]  g_filt_data;
    
    gaussian_filter_proc_ctrl #(
        .IMG_HDISP(IMG_WIDTH),
        .IMG_VDISP(IMG_HEIGHT)
    ) u_g_filter (
        .clk            (clk),
        .rst_n          (rst_n),
        .filter_en      (gaussian_filter_en),
        
        .per_img_vsync  (in_vsync),
        .per_img_href   (in_href),
        .per_img_gray   (in_g),
        
        .post_img_vsync (g_filt_vsync),
        .post_img_href  (g_filt_href),
        .post_img_gray  (g_filt_data)
    );
    
    //========================================================================
    // B通道高斯滤波
    //========================================================================
    wire        b_filt_vsync;
    wire        b_filt_href;
    wire [7:0]  b_filt_data;
    
    gaussian_filter_proc_ctrl #(
        .IMG_HDISP(IMG_WIDTH),
        .IMG_VDISP(IMG_HEIGHT)
    ) u_b_filter (
        .clk            (clk),
        .rst_n          (rst_n),
        .filter_en      (gaussian_filter_en),
        
        .per_img_vsync  (in_vsync),
        .per_img_href   (in_href),
        .per_img_gray   (in_b),
        
        .post_img_vsync (b_filt_vsync),
        .post_img_href  (b_filt_href),
        .post_img_gray  (b_filt_data)
    );
    
    //========================================================================
    // 输出（使用R通道的同步信号，三通道应该一致）
    //========================================================================
    assign out_vsync = r_filt_vsync;
    assign out_href  = r_filt_href;
    assign out_r     = r_filt_data;
    assign out_g     = g_filt_data;
    assign out_b     = b_filt_data;

endmodule
