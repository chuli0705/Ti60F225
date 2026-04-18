// ============================================================================
// AE_Core_with_Gain.v  ——  带增益控制的自动曝光模块
// - 计算每帧平均亮度
// - 快门优先策略：先调整曝光时间，曝光时间到最小值后才调整增益
// - 画面变暗时：先降低增益，增益降到最小后再增大曝光时间
// - 画面变亮时：先降低曝光时间，曝光到最小值后再降低增益  
// - 通过I2C配置通道更新曝光和增益寄存器
// - 寄存器地址：0x3048/0x3049(曝光), 0x3110(增益)
// ============================================================================

module AE_Core_v2 #(
    parameter integer W = 8,                    // 输入像素位宽
    parameter VSYNC_ACTIVE_HIGH = 1'b1,         // 帧内高电平
    parameter [15:0] TARGET_BRIGHTNESS = 128,   // 目标亮度 (对于8bit数据，128约为50%灰度)
    
    // 曝光参数 (注意：数值越小画面越亮！)
    parameter [15:0] EXPOSURE_MIN = 8,          // 最小曝光值（画面最亮，必须为偶数）
    parameter [15:0] EXPOSURE_MAX = 1984,       // 最大曝光值（画面最暗，FRAME_LENGTH-4=1988-4，必须为偶数）
    parameter [15:0] EXPOSURE_DEFAULT = 1000,   // 默认曝光值
    
    // 增益参数 (根据PDF: 0x00~0xB4, 每步0.3dB, 0~54dB范围)
    parameter [7:0]  GAIN_MIN = 8'h00,          // 最小增益(0dB，画面最暗，低噪声)
    parameter [7:0]  GAIN_MAX = 8'h50,          // 最大增益(24dB，限制在模拟增益范围内以降低噪声)
    parameter [7:0]  GAIN_DEFAULT = 8'h00,      // 默认增益(0dB)
    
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

    // I2C配置通道输出（保持与原AE_Core相同的接口）
    output reg                  config_clk,         // 配置时钟
    output reg  [23:0]          config_data,        // 配置数据[23:16]=寄存器地址高8位, [15:8]=寄存器地址低8位, [7:0]=数据
    output reg                  config_data_valid,  // 配置数据有效

    // 调试输出（扩展增益信息）
    output wire [15:0]          dbg_current_exposure,
    output wire [7:0]           dbg_current_gain,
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
    // 3) 曝光和增益计算与更新（快门优先策略）
    // --------------------------------
    reg [15:0] current_exposure;    // 当前曝光值
    reg [7:0]  current_gain;        // 当前增益值
    reg [15:0] new_exposure;        // 新曝光值
    reg [7:0]  new_gain;            // 新增益值
    reg [2:0]  frame_counter;       // 帧计数器
    reg        need_update;         // 需要更新标志
    reg        update_exposure;     // 需要更新曝光
    reg        update_gain;         // 需要更新增益
    reg [15:0] brightness_diff;     // 亮度差异

    // 快门优先策略的调整逻辑
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            current_exposure <= EXPOSURE_DEFAULT;
            current_gain <= GAIN_DEFAULT;
            new_exposure <= EXPOSURE_DEFAULT;
            new_gain <= GAIN_DEFAULT;
            frame_counter <= 0;
            need_update <= 1'b0;
            update_exposure <= 1'b0;
            update_gain <= 1'b0;
            brightness_diff <= 0;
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
                    
                    // 如果差异超过阈值，则调整曝光/增益
                    if(brightness_diff > ADJUST_THRESHOLD) begin
                        
                        // ====================================
                        // 画面过亮：需要降低曝光
                        // 策略：先增大曝光时间(让画面变暗)，到最大值后再降低增益
                        // ====================================
                        if(avg_brightness > TARGET_BRIGHTNESS) begin
                            // 先尝试增大曝光时间
                            if(current_exposure < EXPOSURE_MAX) begin
                                // 计算新的曝光值（增大曝光时间）
                                new_exposure <= current_exposure + ((current_exposure * brightness_diff) >> 8);
                                
                                // 限制在有效范围内，确保是偶数
                                if(new_exposure > EXPOSURE_MAX)
                                    new_exposure <= EXPOSURE_MAX;
                                else if(new_exposure < EXPOSURE_MIN)
                                    new_exposure <= EXPOSURE_MIN;
                                else
                                    new_exposure <= {new_exposure[15:1], 1'b0};
                                
                                new_gain <= current_gain;  // 增益保持不变
                                update_exposure <= 1'b1;
                                update_gain <= 1'b0;
                                need_update <= 1'b1;
                            end
                            // 曝光已到最大，降低增益
                            else if(current_gain > GAIN_MIN) begin
                                new_exposure <= current_exposure;  // 曝光保持不变
                                
                                // 计算新的增益值（降低增益）
                                if(current_gain >= 8'h10)
                                    new_gain <= current_gain - 8'h08;  // 减少2.4dB
                                else
                                    new_gain <= GAIN_MIN;
                                
                                update_exposure <= 1'b0;
                                update_gain <= 1'b1;
                                need_update <= 1'b1;
                            end
                        end
                        
                        // ====================================
                        // 画面过暗：需要增加曝光
                        // 策略：先降低增益(减少噪声)，增益到最小后再减小曝光时间
                        // ====================================
                        else begin
                            // 先尝试降低增益（如果增益不是最小）
                            if(current_gain > GAIN_MIN) begin
                                new_exposure <= current_exposure;  // 曝光保持不变
                                
                                // 计算新的增益值（降低增益）
                                if(current_gain >= 8'h10)
                                    new_gain <= current_gain - 8'h08;  // 减少2.4dB
                                else
                                    new_gain <= GAIN_MIN;
                                
                                update_exposure <= 1'b0;
                                update_gain <= 1'b1;
                                need_update <= 1'b1;
                            end
                            // 增益已最小，减小曝光时间
                            else if(current_exposure > EXPOSURE_MIN) begin
                                // 计算新的曝光值（减小曝光时间）
                                new_exposure <= current_exposure - ((current_exposure * brightness_diff) >> 8);
                                
                                // 限制在有效范围内，确保是偶数
                                if(new_exposure < EXPOSURE_MIN)
                                    new_exposure <= EXPOSURE_MIN;
                                else if(new_exposure > EXPOSURE_MAX)
                                    new_exposure <= EXPOSURE_MAX;
                                else
                                    new_exposure <= {new_exposure[15:1], 1'b0};
                                
                                new_gain <= current_gain;  // 增益保持不变
                                update_exposure <= 1'b1;
                                update_gain <= 1'b0;
                                need_update <= 1'b1;
                            end
                            // 曝光已到最小，增大增益
                            else if(current_gain < GAIN_MAX) begin
                                new_exposure <= current_exposure;  // 曝光保持不变
                                
                                // 计算新的增益值（增大增益）
                                if((GAIN_MAX - current_gain) >= 8'h10)
                                    new_gain <= current_gain + 8'h08;  // 增加2.4dB
                                else
                                    new_gain <= GAIN_MAX;
                                
                                update_exposure <= 1'b0;
                                update_gain <= 1'b1;
                                need_update <= 1'b1;
                            end
                        end
                    end
                end
            end
            
            // 更新完成后清除标志
            if (done_pulse) begin
			  if (update_exposure) current_exposure <= new_exposure;
			  if (update_gain)     current_gain     <= new_gain;
			  need_update      <= 1'b0;
			  update_exposure  <= 1'b0;
			  update_gain      <= 1'b0;
			end
        end
    end


	// 记录前一拍的状态
	reg [3:0] i2c_state_d;    // 位宽按你实际状态位宽
	always @(posedge clk or negedge rst_n) begin
	  if (!rst_n) i2c_state_d <= IDLE;
	  else        i2c_state_d <= i2c_state;
	end

	// 从非 DONE 跳到 DONE 的单拍脉冲
	wire done_pulse = (i2c_state_d != DONE) && (i2c_state == DONE);

    // --------------------------------
    // 4) I2C配置输出（状态机）- 扩展以支持增益寄存器
    // --------------------------------
    localparam IDLE           = 4'd0;
    localparam WRITE_EXP_LOW  = 4'd1;
    localparam WAIT_EXP_LOW   = 4'd2;
    localparam WRITE_EXP_HIGH = 4'd3;
    localparam WAIT_EXP_HIGH  = 4'd4;
    localparam WRITE_GAIN     = 4'd5;
    localparam WAIT_GAIN      = 4'd6;
    localparam DONE           = 4'd7;

    reg [3:0]  i2c_state;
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
                        // 根据需要更新的内容决定起始状态
                        if(update_exposure)
                            i2c_state <= WRITE_EXP_LOW;
                        else if(update_gain)
                            i2c_state <= WRITE_GAIN;
                        wait_cnt <= 0;
                    end
                end
                
                // ========== 曝光寄存器写入 ==========
                WRITE_EXP_LOW: begin
                    // 写0x3048寄存器（低8位）
                    config_data <= {8'h30, 8'h48, new_exposure[7:0]};
                    config_data_valid <= 1'b1;
                    config_clk <= 1'b1;
                    i2c_state <= WAIT_EXP_LOW;
                end
                
                WAIT_EXP_LOW: begin
                    config_clk <= 1'b0;
                    wait_cnt <= wait_cnt + 1'b1;
                    // 等待I2C模块处理
                    if(wait_cnt >= 100) begin
                        wait_cnt <= 0;
                        i2c_state <= WRITE_EXP_HIGH;
                    end
                end
                
                WRITE_EXP_HIGH: begin
                    // 写0x3049寄存器（高8位）
                    config_data <= {8'h30, 8'h49, new_exposure[15:8]};
                    config_data_valid <= 1'b1;
                    config_clk <= 1'b1;
                    i2c_state <= WAIT_EXP_HIGH;
                end
                
                WAIT_EXP_HIGH: begin
                    config_clk <= 1'b0;
                    wait_cnt <= wait_cnt + 1'b1;
                    if(wait_cnt >= 100) begin
                        wait_cnt <= 0;
                        // 如果还需要更新增益，继续；否则完成
                        if(update_gain)
                            i2c_state <= WRITE_GAIN;
                        else
                            i2c_state <= DONE;
                    end
                end
                
                // ========== 增益寄存器写入 ==========
                WRITE_GAIN: begin
                    // 写0x3110寄存器（增益值）
                    config_data <= {8'h31, 8'h10, new_gain};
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
    assign dbg_current_gain = current_gain;
    assign dbg_brightness = avg_brightness;
    assign dbg_update = need_update;

endmodule
