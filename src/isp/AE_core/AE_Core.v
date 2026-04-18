// ============================================================================
// AE_Core.v  ——  自动曝光控制模块
// - 计算每帧平均亮度
// - 简单的比例调整算法
// - 通过I2C配置通道更新曝光寄存器
// - 只调整曝光，不调整增益
// ============================================================================

module AE_Core #(
    parameter integer W = 8,                    // 输入像素位宽
    parameter VSYNC_ACTIVE_HIGH = 1'b1,         // 帧内高电平
    parameter [15:0] TARGET_BRIGHTNESS = 128,   // 目标亮度 (对于8bit数据，128约为50%灰度)
    parameter [15:0] EXPOSURE_MIN = 16,         // 最小曝光值（必须为偶数）
    parameter [15:0] EXPOSURE_MAX = 1984,       // 最大曝光值（FRAME_LENGTH-4=1988-4，必须为偶数）
    parameter [15:0] EXPOSURE_DEFAULT = 1000,   // 默认曝光值
    parameter integer ADJUST_THRESHOLD = 10,    // 调整阈值（当亮度差异大于此值时才调整）
    parameter integer UPDATE_INTERVAL = 2       // 更新间隔（每N帧更新一次曝光）
)(
    input  wire                 clk,
    input  wire                 rst_n,

    // 来自AWB_Core的输入
    input  wire                 in_vsync,
    input  wire                 in_href,
    input  wire [W-1:0]         in_r,
    input  wire [W-1:0]         in_g,
    input  wire [W-1:0]         in_b,

    // 输出到下一级
    output reg                  out_vsync,
    output reg                  out_href,
    output reg  [W-1:0]         out_r,
    output reg  [W-1:0]         out_g,
    output reg  [W-1:0]         out_b,

    // I2C配置通道输出
    output reg                  config_clk,         // 配置时钟
    output reg  [23:0]          config_data,        // 配置数据[23:16]=寄存器地址高8位, [15:8]=寄存器地址低8位, [7:0]=数据
    output reg                  config_data_valid,  // 配置数据有效

    // 调试输出
    output wire [15:0]          dbg_current_exposure,
    output wire [15:0]          dbg_brightness,
    output wire                 dbg_update
);

    // --------------------------------
    // 0) VSYNC 边沿检测
    // --------------------------------
    wire vs_in_frame = VSYNC_ACTIVE_HIGH ? in_vsync : ~in_vsync;
    reg  vs_d1, vs_d2;
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin 
            vs_d1 <= 1'b0; 
            vs_d2 <= 1'b0; 
        end else begin 
            vs_d1 <= vs_in_frame; 
            vs_d2 <= vs_d1; 
        end
    end
    wire frame_start = (~vs_d2) &  vs_d1;  // 上升沿：进帧
    wire frame_end   =  vs_d2  & (~vs_d1); // 下降沿：出帧

    // --------------------------------
    // 1) 数据流水延迟（1拍）
    // --------------------------------
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            out_vsync <= 1'b0;
            out_href  <= 1'b0;
            out_r     <= 0;
            out_g     <= 0;
            out_b     <= 0;
        end else begin
            out_vsync <= in_vsync;
            out_href  <= in_href;
            out_r     <= in_r;
            out_g     <= in_g;
            out_b     <= in_b;
        end
    end

    // --------------------------------
    // 2) 亮度统计（使用简单的平均）
    // --------------------------------
    reg [31:0] acc_brightness;  // 累加亮度
    reg [19:0] acc_cnt;         // 像素计数
    reg [31:0] sum_brightness;  // 一帧总亮度
    reg [19:0] pix_cnt;         // 一帧像素总数
    reg [15:0] avg_brightness;  // 平均亮度
    reg        stats_valid;     // 统计有效

    // 计算像素亮度（简单平均）
    wire [9:0] pixel_brightness = (in_r + in_g + in_b) / 3;

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            acc_brightness <= 0;
            acc_cnt <= 0;
            sum_brightness <= 0;
            pix_cnt <= 0;
            avg_brightness <= TARGET_BRIGHTNESS;
            stats_valid <= 0;
        end else begin
            stats_valid <= 1'b0;

            if(frame_start) begin
                // 帧开始，清零累加器
                acc_brightness <= 0;
                acc_cnt <= 0;
            end

            if(vs_in_frame && in_href) begin
                // 帧内有效像素，累加
                acc_brightness <= acc_brightness + pixel_brightness;
                acc_cnt <= acc_cnt + 1'b1;
            end

            if(frame_end) begin
                // 帧结束，保存统计结果
                sum_brightness <= acc_brightness;
                pix_cnt <= acc_cnt;
                stats_valid <= 1'b1;
                
                // 计算平均亮度（避免除零）
                if(acc_cnt > 0) begin
                    avg_brightness <= acc_brightness / acc_cnt;
                end
            end
        end
    end

    // --------------------------------
    // 3) 曝光计算与更新
    // --------------------------------
    reg [15:0] current_exposure;    // 当前曝光值
    reg [15:0] new_exposure;        // 新曝光值
    reg [2:0]  frame_counter;       // 帧计数器
    reg        need_update;         // 需要更新标志
    reg [15:0] brightness_diff;     // 亮度差异
    reg [31:0] temp_exposure;       // 临时曝光值

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            current_exposure <= EXPOSURE_DEFAULT;
            new_exposure <= EXPOSURE_DEFAULT;
            frame_counter <= 0;
            need_update <= 1'b0;
            brightness_diff <= 0;
            temp_exposure <= 0;
        end else begin
            if(stats_valid) begin
                frame_counter <= frame_counter + 1'b1;
                
                // 每隔UPDATE_INTERVAL帧更新一次
                if(frame_counter >= UPDATE_INTERVAL) begin
                    frame_counter <= 0;
                    
                    // 计算亮度差异
                    if(avg_brightness > TARGET_BRIGHTNESS)
                        brightness_diff <= avg_brightness - TARGET_BRIGHTNESS;
                    else
                        brightness_diff <= TARGET_BRIGHTNESS - avg_brightness;
                    
                    // 如果差异超过阈值，则调整曝光
                    if(brightness_diff > ADJUST_THRESHOLD) begin
                        // 简单的比例调整算法
                        // new_exposure = current_exposure * (TARGET / current_brightness)
                        
                        if(avg_brightness > 0) begin
                            temp_exposure <= (current_exposure * TARGET_BRIGHTNESS) / avg_brightness;
                            
                            // 限制在有效范围内
                            if(temp_exposure < EXPOSURE_MIN)
                                new_exposure <= EXPOSURE_MIN;
                            else if(temp_exposure > EXPOSURE_MAX)
                                new_exposure <= EXPOSURE_MAX;
                            else
                                // 确保是偶数
                                new_exposure <= {temp_exposure[15:1], 1'b0};
                            
                            need_update <= 1'b1;
                        end
                    end
                end
            end
            
            // 更新完成后清除标志
            if(config_data_valid) begin
                current_exposure <= new_exposure;
                need_update <= 1'b0;
            end
        end
    end

    // --------------------------------
    // 4) I2C配置输出（状态机）
    // --------------------------------
    localparam IDLE       = 3'd0;
    localparam WRITE_LOW  = 3'd1;
    localparam WAIT_LOW   = 3'd2;
    localparam WRITE_HIGH = 3'd3;
    localparam WAIT_HIGH  = 3'd4;
    localparam DONE       = 3'd5;

    reg [2:0]  i2c_state;
    reg [7:0]  wait_cnt;

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            i2c_state <= IDLE;
            config_clk <= 1'b0;
            config_data <= 24'h0;
            config_data_valid <= 1'b0;
            wait_cnt <= 0;
        end else begin
            // 默认值
            config_data_valid <= 1'b0;
            
            case(i2c_state)
                IDLE: begin
                    if(need_update) begin
                        i2c_state <= WRITE_LOW;
                        wait_cnt <= 0;
                    end
                end
                
                WRITE_LOW: begin
                    // 写0x3048寄存器（低8位）
                    config_data <= {8'h30, 8'h48, new_exposure[7:0]};
                    config_data_valid <= 1'b1;
                    config_clk <= 1'b1;
                    i2c_state <= WAIT_LOW;
                end
                
                WAIT_LOW: begin
                    config_clk <= 1'b0;
                    wait_cnt <= wait_cnt + 1'b1;
                    // 等待一段时间（给I2C模块处理时间）
                    if(wait_cnt >= 100) begin
                        wait_cnt <= 0;
                        i2c_state <= WRITE_HIGH;
                    end
                end
                
                WRITE_HIGH: begin
                    // 写0x3049寄存器（高8位）
                    config_data <= {8'h30, 8'h49, new_exposure[15:8]};
                    config_data_valid <= 1'b1;
                    config_clk <= 1'b1;
                    i2c_state <= WAIT_HIGH;
                end
                
                WAIT_HIGH: begin
                    config_clk <= 1'b0;
                    wait_cnt <= wait_cnt + 1'b1;
                    if(wait_cnt >= 100) begin
                        wait_cnt <= 0;
                        i2c_state <= DONE;
                    end
                end
                
                DONE: begin
                    i2c_state <= IDLE;
                end
                
                default: begin
                    i2c_state <= IDLE;
                end
            endcase
        end
    end

    // --------------------------------
    // 5) 调试输出
    // --------------------------------
    assign dbg_current_exposure = current_exposure;
    assign dbg_brightness = avg_brightness;
    assign dbg_update = need_update;

endmodule
