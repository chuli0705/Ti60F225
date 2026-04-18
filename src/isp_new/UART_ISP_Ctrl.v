`timescale 1ns/1ps
//============================================================================
// UART_ISP_Ctrl - 串口ISP控制模块（添加高斯滤波控制）
// 
// 通信协议：
//   帧格式: [CMD] [PARAM1] [0xFF] [0xFF] [0xFF]
//   
//   CMD命令列表:
//   0x01 - 灰度控制       PARAM1: 0x00=关闭, 0x01=开启
//   0x02 - 负片控制       PARAM1: 0x00=关闭, 0x01=开启  (预留)
//   0x03 - 对比度调节     PARAM1: 0-255 (128=1.0x)
//   0x04 - 亮度调节       PARAM1: 0-255 (128=无偏移)    (预留)
//   0x05 - 坏点校正开关   PARAM1: 0x00=关闭, 0x01=开启
//   0x06 - 坏点检测阈值   PARAM1: 0-255 (建议32-50)
//   0x07 - 饱和度调节     PARAM1: 0-255 (0=灰度, 128=原始, 255=最大)
//   0x08 - 均值滤波开关   PARAM1: 0x00=关闭, 0x01=开启
//   0x09 - 高斯滤波开关   PARAM1: 0x00=关闭, 0x01=开启 ★新增★
//   0xFF - 查询状态       无参数，直接发帧尾
//
//   回复格式: [0xAA] [CMD] [STATUS] [0xFF] [0xFF] [0xFF]
//   STATUS: 0x00=成功, 0x02=命令错误
//
// 注意：均值滤波(0x08)和高斯滤波(0x09)建议只开启其中一个
//============================================================================

module UART_ISP_Ctrl #(
    parameter CLK_FREQ = 96000000,
    parameter TIMEOUT_MS = 100
)(
    input  wire        clk,
    input  wire        rst_n,
    
    // UART接收接口
    input  wire [7:0]  uart_rx_data,
    input  wire        uart_rx_flag,
    
    // UART发送接口
    output reg  [7:0]  uart_tx_data,
    output reg         uart_tx_en,
    input  wire        uart_tx_done,
    
    // ISP控制输出
    output reg         grayscale_en,
    output reg         negative_en,
    output reg  [7:0]  contrast_val,
    output reg  [7:0]  brightness_val,
    output reg         dpc_en,              // 坏点校正开关
    output reg  [7:0]  dpc_thresh,          // 坏点检测阈值
    output reg  [7:0]  saturation_val,      // 饱和度值
    output reg         mean_filter_en,      // 均值滤波开关
    output reg         gaussian_filter_en   // 高斯滤波开关 ★新增★
);

    //========================================================================
    // 参数定义
    //========================================================================
    localparam TIMEOUT_CNT = (CLK_FREQ / 1000) * TIMEOUT_MS;
    
    // 命令定义
    localparam CMD_GRAYSCALE      = 8'h01;
    localparam CMD_NEGATIVE       = 8'h02;
    localparam CMD_CONTRAST       = 8'h03;
    localparam CMD_BRIGHTNESS     = 8'h04;
    localparam CMD_DPC_EN         = 8'h05;
    localparam CMD_DPC_TH         = 8'h06;
    localparam CMD_SATURATION     = 8'h07;
    localparam CMD_MEAN_FILTER    = 8'h08;
    localparam CMD_GAUSSIAN_FILTER= 8'h09;  // ★新增★
    localparam CMD_QUERY          = 8'hFF;
    
    // 主状态机状态
    localparam ST_IDLE     = 5'd0;
    localparam ST_PARAM1   = 5'd1;
    localparam ST_TAIL1    = 5'd2;
    localparam ST_TAIL2    = 5'd3;
    localparam ST_TAIL3    = 5'd4;
    localparam ST_EXECUTE  = 5'd5;
    localparam ST_TX0      = 5'd6;
    localparam ST_TX0_WAIT = 5'd7;
    localparam ST_TX1      = 5'd8;
    localparam ST_TX1_WAIT = 5'd9;
    localparam ST_TX2      = 5'd10;
    localparam ST_TX2_WAIT = 5'd11;
    localparam ST_TX3      = 5'd12;
    localparam ST_TX3_WAIT = 5'd13;
    localparam ST_TX4      = 5'd14;
    localparam ST_TX4_WAIT = 5'd15;
    localparam ST_TX5      = 5'd16;
    localparam ST_TX5_WAIT = 5'd17;
    
    localparam STATUS_OK      = 8'h00;
    localparam STATUS_CMD_ERR = 8'h02;
    
    //========================================================================
    // 寄存器定义
    //========================================================================
    reg [4:0]  state;
    reg [7:0]  cmd_reg;
    reg [7:0]  param1_reg;
    reg [7:0]  status_reg;
    reg [23:0] timeout_cnt;
    
    //========================================================================
    // 超时检测
    //========================================================================
    wire timeout = (timeout_cnt >= TIMEOUT_CNT);
    
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            timeout_cnt <= 24'd0;
        end
        else if (state == ST_IDLE || uart_rx_flag) begin
            timeout_cnt <= 24'd0;
        end
        else if (state <= ST_TAIL3 && !timeout) begin
            timeout_cnt <= timeout_cnt + 1'b1;
        end
    end
    
    //========================================================================
    // 主状态机
    //========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= ST_IDLE;
            cmd_reg     <= 8'd0;
            param1_reg  <= 8'd0;
            uart_tx_data<= 8'd0;
            uart_tx_en  <= 1'b0;
        end
        else begin
            uart_tx_en <= 1'b0;
            
            case (state)
                ST_IDLE: begin
                    if (uart_rx_flag) begin
                        cmd_reg <= uart_rx_data;
                        if (uart_rx_data == CMD_QUERY)
                            state <= ST_TAIL1;
                        else
                            state <= ST_PARAM1;
                    end
                end
                
                ST_PARAM1: begin
                    if (timeout) state <= ST_IDLE;
                    else if (uart_rx_flag) begin
                        param1_reg <= uart_rx_data;
                        state <= ST_TAIL1;
                    end
                end
                
                ST_TAIL1: begin
                    if (timeout) state <= ST_IDLE;
                    else if (uart_rx_flag)
                        state <= (uart_rx_data == 8'hFF) ? ST_TAIL2 : ST_IDLE;
                end
                
                ST_TAIL2: begin
                    if (timeout) state <= ST_IDLE;
                    else if (uart_rx_flag)
                        state <= (uart_rx_data == 8'hFF) ? ST_TAIL3 : ST_IDLE;
                end
                
                ST_TAIL3: begin
                    if (timeout) state <= ST_IDLE;
                    else if (uart_rx_flag)
                        state <= (uart_rx_data == 8'hFF) ? ST_EXECUTE : ST_IDLE;
                end
                
                ST_EXECUTE: begin
                    state <= ST_TX0;
                end
                
                ST_TX0: begin
                    uart_tx_data <= 8'hAA;
                    uart_tx_en   <= 1'b1;
                    state        <= ST_TX0_WAIT;
                end
                
                ST_TX0_WAIT: begin
                    if (uart_tx_done) state <= ST_TX1;
                end
                
                ST_TX1: begin
                    uart_tx_data <= cmd_reg;
                    uart_tx_en   <= 1'b1;
                    state        <= ST_TX1_WAIT;
                end
                
                ST_TX1_WAIT: begin
                    if (uart_tx_done) state <= ST_TX2;
                end
                
                ST_TX2: begin
                    uart_tx_data <= status_reg;
                    uart_tx_en   <= 1'b1;
                    state        <= ST_TX2_WAIT;
                end
                
                ST_TX2_WAIT: begin
                    if (uart_tx_done) state <= ST_TX3;
                end
                
                ST_TX3: begin
                    uart_tx_data <= 8'hFF;
                    uart_tx_en   <= 1'b1;
                    state        <= ST_TX3_WAIT;
                end
                
                ST_TX3_WAIT: begin
                    if (uart_tx_done) state <= ST_TX4;
                end
                
                ST_TX4: begin
                    uart_tx_data <= 8'hFF;
                    uart_tx_en   <= 1'b1;
                    state        <= ST_TX4_WAIT;
                end
                
                ST_TX4_WAIT: begin
                    if (uart_tx_done) state <= ST_TX5;
                end
                
                ST_TX5: begin
                    uart_tx_data <= 8'hFF;
                    uart_tx_en   <= 1'b1;
                    state        <= ST_TX5_WAIT;
                end
                
                ST_TX5_WAIT: begin
                    if (uart_tx_done) state <= ST_IDLE;
                end
                
                default: state <= ST_IDLE;
            endcase
        end
    end
    
    //========================================================================
    // ISP控制寄存器更新
    //========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            grayscale_en      <= 1'b0;
            negative_en       <= 1'b0;
            contrast_val      <= 8'd128;
            brightness_val    <= 8'd128;
            dpc_en            <= 1'b0;
            dpc_thresh        <= 8'd40;
            saturation_val    <= 8'd128;
            mean_filter_en    <= 1'b0;
            gaussian_filter_en<= 1'b0;     // ★新增：默认关闭★
            status_reg        <= STATUS_OK;
        end
        else if (state == ST_EXECUTE) begin
            case (cmd_reg)
                CMD_GRAYSCALE: begin
                    grayscale_en <= (param1_reg != 8'h00);
                    status_reg   <= STATUS_OK;
                end
                
                CMD_NEGATIVE: begin
                    negative_en <= (param1_reg != 8'h00);
                    status_reg  <= STATUS_OK;
                end
                
                CMD_CONTRAST: begin
                    contrast_val <= param1_reg;
                    status_reg   <= STATUS_OK;
                end
                
                CMD_BRIGHTNESS: begin
                    brightness_val <= param1_reg;
                    status_reg     <= STATUS_OK;
                end
                
                CMD_DPC_EN: begin
                    dpc_en     <= (param1_reg != 8'h00);
                    status_reg <= STATUS_OK;
                end
                
                CMD_DPC_TH: begin
                    dpc_thresh <= param1_reg;
                    status_reg <= STATUS_OK;
                end
                
                CMD_SATURATION: begin
                    saturation_val <= param1_reg;
                    status_reg     <= STATUS_OK;
                end
                
                CMD_MEAN_FILTER: begin
                    mean_filter_en <= (param1_reg != 8'h00);
                    status_reg     <= STATUS_OK;
                end
                
                CMD_GAUSSIAN_FILTER: begin  // ★新增★
                    gaussian_filter_en <= (param1_reg != 8'h00);
                    status_reg         <= STATUS_OK;
                end
                
                CMD_QUERY: begin
                    status_reg <= STATUS_OK;
                end
                
                default: begin
                    status_reg <= STATUS_CMD_ERR;
                end
            endcase
        end
    end

endmodule