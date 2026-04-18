// ============================================================================
// AE_Core_Fixed.v  ——  修正后的自动曝光模块
// 
// 关键修正：
// 1. 正确理解A2020的曝光关系：SHUTTER0越大画面越暗
// 2. 修复亮度计算时序问题，避免组合逻辑环路
// 3. 优化增益调整步长，防止振荡
// 4. 添加饱和保护和死区控制
// ============================================================================

module AE_Core_v2 #(
    parameter integer W = 8,
    parameter VSYNC_ACTIVE_HIGH = 1'b1,
    parameter [15:0] TARGET_BRIGHTNESS = 60,    // 目标亮度（推荐40-80）
    
    // 曝光参数（SHUTTER0寄存器值）
    parameter [15:0] EXPOSURE_MIN = 8,          // 最小SHUTTER0（画面最亮）
    parameter [15:0] EXPOSURE_MAX = 1984,       // 最大SHUTTER0（画面最暗，FRAME_LENGTH-4）
    parameter [15:0] EXPOSURE_DEFAULT = 1000,   // 默认SHUTTER0
    
    // 增益参数（GAIN_0寄存器值，0x00=0dB, 0xB4=54dB, 步进0.3dB）
    parameter [7:0]  GAIN_MIN = 8'h00,          // 最小增益 0dB（低噪声）
    parameter [7:0]  GAIN_MAX = 8'h50,          // 最大增益 24dB（限制在模拟增益范围）
    parameter [7:0]  GAIN_DEFAULT = 8'h20,      // 默认增益 9.6dB
    
    parameter integer ADJUST_THRESHOLD = 5,     // 调整阈值（降低以提高响应速度）
    parameter integer UPDATE_INTERVAL = 2       // 更新间隔（帧数）
)(
    input  wire                 clk,
    input  wire                 rst_n,

    // 输入
    input  wire                 in_vsync,
    input  wire                 in_href,
    input  wire [W-1:0]         in_r,
    input  wire [W-1:0]         in_g,
    input  wire [W-1:0]         in_b,

    // 输出
    output reg                  out_vsync,
    output reg                  out_href,
    output reg  [W-1:0]         out_r,
    output reg  [W-1:0]         out_g,
    output reg  [W-1:0]         out_b,

    // I2C配置通道
    output reg                  config_clk,
    output reg  [23:0]          config_data,
    output reg                  config_data_valid,

    // 调试输出
    output wire [15:0]          dbg_current_exposure,
    output wire [7:0]           dbg_current_gain,
    output wire [15:0]          dbg_brightness,
    output wire                 dbg_update
);

    // ========================================
    // 0) VSYNC边沿检测
    // ========================================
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
    wire frame_start = (~vs_d2) &  vs_d1;
    wire frame_end   =  vs_d2  & (~vs_d1);

    // ========================================
    // 1) 数据透传（1拍延迟）
    // ========================================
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

    // ========================================
    // 2) 亮度统计
    // ========================================
    reg [31:0] acc_brightness;
    reg [19:0] acc_cnt;
    reg [15:0] avg_brightness;
    reg        stats_valid;

    // 使用加权平均（绿色权重更高，符合人眼感知）
    wire [9:0] pixel_brightness = (in_r + (in_g << 1) + in_b) >> 2;

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            acc_brightness <= 0;
            acc_cnt <= 0;
            avg_brightness <= TARGET_BRIGHTNESS;
            stats_valid <= 0;
        end else begin
            stats_valid <= 1'b0;

            if(frame_start) begin
                acc_brightness <= 0;
                acc_cnt <= 0;
            end

            if(vs_in_frame && in_href) begin
                acc_brightness <= acc_brightness + pixel_brightness;
                acc_cnt <= acc_cnt + 1'b1;
            end

            if(frame_end && acc_cnt > 0) begin
                avg_brightness <= acc_brightness / acc_cnt;
                stats_valid <= 1'b1;
            end
        end
    end

    // ========================================
    // 3) AE控制逻辑（修正版）
    // ========================================
    reg [15:0] current_exposure;
    reg [7:0]  current_gain;
    reg [15:0] target_exposure;     // 新增：目标曝光值
    reg [7:0]  target_gain;         // 新增：目标增益值
    reg [2:0]  frame_counter;
    reg        need_update;
    reg        update_exposure;
    reg        update_gain;

    // 计算调整量（带限幅）
    function [15:0] calc_exposure_delta;
        input [15:0] current;
        input [15:0] brightness;
        input [15:0] target_br;
        reg [31:0] temp;
        reg [15:0] delta;
        begin
            if(brightness > target_br) begin
                temp = (current * (brightness - target_br)) / target_br;
            end else begin
                temp = (current * (target_br - brightness)) / target_br;
            end
            // 限制单次调整幅度，防止过冲
            if(temp > current >> 2)  // 最大调整25%
                delta = current >> 2;
            else
                delta = temp[15:0];
            
            calc_exposure_delta = (delta < 2) ? 2 : {delta[15:1], 1'b0};  // 确保偶数
        end
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            current_exposure <= EXPOSURE_DEFAULT;
            current_gain <= GAIN_DEFAULT;
            target_exposure <= EXPOSURE_DEFAULT;
            target_gain <= GAIN_DEFAULT;
            frame_counter <= 0;
            need_update <= 1'b0;
            update_exposure <= 1'b0;
            update_gain <= 1'b0;
        end else begin
            if(stats_valid) begin
                frame_counter <= frame_counter + 1'b1;
                
                if(frame_counter >= UPDATE_INTERVAL) begin
                    frame_counter <= 0;
                    
                    // 计算亮度差异
                    if((avg_brightness > TARGET_BRIGHTNESS + ADJUST_THRESHOLD) ||
                       (avg_brightness + ADJUST_THRESHOLD < TARGET_BRIGHTNESS)) begin
                        
                        // ================================================
                        // 画面过亮：avg_brightness > TARGET_BRIGHTNESS
                        // 策略：
                        // 1. 优先增大SHUTTER0（减少曝光时长）
                        // 2. SHUTTER0到最大后，降低增益
                        // ================================================
                        if(avg_brightness > TARGET_BRIGHTNESS) begin
                            // Step 1: 增大SHUTTER0（让画面变暗）
                            if(current_exposure < EXPOSURE_MAX) begin
                                target_exposure <= current_exposure + calc_exposure_delta(
                                    current_exposure, avg_brightness, TARGET_BRIGHTNESS
                                );
                                
                                // 限幅并确保偶数
                                if(target_exposure > EXPOSURE_MAX)
                                    target_exposure <= EXPOSURE_MAX;
                                else if(target_exposure < EXPOSURE_MIN)
                                    target_exposure <= EXPOSURE_MIN;
                                
                                target_gain <= current_gain;
                                update_exposure <= 1'b1;
                                update_gain <= 1'b0;
                                need_update <= 1'b1;
                            end
                            // Step 2: SHUTTER0已最大，降低增益
                            else if(current_gain > GAIN_MIN) begin
                                target_exposure <= current_exposure;
                                
                                // 动态调整增益步长
                                if(avg_brightness > (TARGET_BRIGHTNESS << 1))
                                    target_gain <= (current_gain > 8'h08) ? (current_gain - 8'h08) : GAIN_MIN;
                                else
                                    target_gain <= (current_gain > 8'h04) ? (current_gain - 8'h04) : GAIN_MIN;
                                
                                update_exposure <= 1'b0;
                                update_gain <= 1'b1;
                                need_update <= 1'b1;
                            end
                        end
                        
                        // ================================================
                        // 画面过暗：avg_brightness < TARGET_BRIGHTNESS
                        // 策略：
                        // 1. 优先减小SHUTTER0（增加曝光时长）
                        // 2. SHUTTER0到最小后，增加增益
                        // ================================================
                        else begin
                            // Step 1: 减小SHUTTER0（让画面变亮）
                            if(current_exposure > EXPOSURE_MIN) begin
                                target_exposure <= current_exposure - calc_exposure_delta(
                                    current_exposure, avg_brightness, TARGET_BRIGHTNESS
                                );
                                
                                // 限幅并确保偶数
                                if(target_exposure < EXPOSURE_MIN)
                                    target_exposure <= EXPOSURE_MIN;
                                else if(target_exposure > EXPOSURE_MAX)
                                    target_exposure <= EXPOSURE_MAX;
                                
                                target_gain <= current_gain;
                                update_exposure <= 1'b1;
                                update_gain <= 1'b0;
                                need_update <= 1'b1;
                            end
                            // Step 2: SHUTTER0已最小，增加增益
                            else if(current_gain < GAIN_MAX) begin
                                target_exposure <= current_exposure;
                                
                                // 动态调整增益步长
                                if(avg_brightness < (TARGET_BRIGHTNESS >> 1))
                                    target_gain <= ((GAIN_MAX - current_gain) > 8'h08) ? 
                                                   (current_gain + 8'h08) : GAIN_MAX;
                                else
                                    target_gain <= ((GAIN_MAX - current_gain) > 8'h04) ? 
                                                   (current_gain + 8'h04) : GAIN_MAX;
                                
                                update_exposure <= 1'b0;
                                update_gain <= 1'b1;
                                need_update <= 1'b1;
                            end
                        end
                    end
                end
            end
            
            // 更新完成后同步参数
            if(done_pulse) begin
                if(update_exposure) current_exposure <= target_exposure;
                if(update_gain)     current_gain     <= target_gain;
                need_update      <= 1'b0;
                update_exposure  <= 1'b0;
                update_gain      <= 1'b0;
            end
        end
    end

    // ========================================
    // 4) I2C配置状态机
    // ========================================
    localparam IDLE           = 4'd0;
    localparam WRITE_EXP_LOW  = 4'd1;
    localparam WAIT_EXP_LOW   = 4'd2;
    localparam WRITE_EXP_HIGH = 4'd3;
    localparam WAIT_EXP_HIGH  = 4'd4;
    localparam WRITE_GAIN     = 4'd5;
    localparam WAIT_GAIN      = 4'd6;
    localparam DONE           = 4'd7;

    reg [3:0] i2c_state;
    reg [3:0] i2c_state_d;
    reg [7:0] wait_cnt;

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            i2c_state_d <= IDLE;
        end else begin
            i2c_state_d <= i2c_state;
        end
    end

    wire done_pulse = (i2c_state_d != DONE) && (i2c_state == DONE);

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            i2c_state <= IDLE;
            config_clk <= 1'b0;
            config_data <= 24'h0;
            config_data_valid <= 1'b0;
            wait_cnt <= 0;
        end else begin
            config_data_valid <= 1'b0;
            
            case(i2c_state)
                IDLE: begin
                    if(need_update) begin
                        if(update_exposure)
                            i2c_state <= WRITE_EXP_LOW;
                        else if(update_gain)
                            i2c_state <= WRITE_GAIN;
                        wait_cnt <= 0;
                    end
                end
                
                WRITE_EXP_LOW: begin
                    config_data <= {8'h30, 8'h48, target_exposure[7:0]};
                    config_data_valid <= 1'b1;
                    config_clk <= 1'b1;
                    i2c_state <= WAIT_EXP_LOW;
                end
                
                WAIT_EXP_LOW: begin
                    config_clk <= 1'b0;
                    wait_cnt <= wait_cnt + 1'b1;
                    if(wait_cnt >= 100) begin
                        wait_cnt <= 0;
                        i2c_state <= WRITE_EXP_HIGH;
                    end
                end
                
                WRITE_EXP_HIGH: begin
                    config_data <= {8'h30, 8'h49, target_exposure[15:8]};
                    config_data_valid <= 1'b1;
                    config_clk <= 1'b1;
                    i2c_state <= WAIT_EXP_HIGH;
                end
                
                WAIT_EXP_HIGH: begin
                    config_clk <= 1'b0;
                    wait_cnt <= wait_cnt + 1'b1;
                    if(wait_cnt >= 100) begin
                        wait_cnt <= 0;
                        i2c_state <= (update_gain) ? WRITE_GAIN : DONE;
                    end
                end
                
                WRITE_GAIN: begin
                    config_data <= {8'h31, 8'h10, target_gain};
                    config_data_valid <= 1'b1;
                    config_clk <= 1'b1;
                    i2c_state <= WAIT_GAIN;
                end
                
                WAIT_GAIN: begin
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
                
                default: i2c_state <= IDLE;
            endcase
        end
    end

    // ========================================
    // 5) 调试输出
    // ========================================
    assign dbg_current_exposure = current_exposure;
    assign dbg_current_gain = current_gain;
    assign dbg_brightness = avg_brightness;
    assign dbg_update = need_update;

endmodule