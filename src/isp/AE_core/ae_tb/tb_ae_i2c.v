`timescale 1ns/1ps
module tb_ae_i2c;

  // ================= Clock / Reset =================
  reg clk = 0;
  reg rst_n = 0;
  localparam CLK_PERIOD_NS = 20; // 50 MHz
  always #(CLK_PERIOD_NS/2) clk = ~clk;

  initial begin
    rst_n = 0;
    repeat (10) @(posedge clk);
    rst_n = 1;
  end

  // ================= LCD Timing (小分辨率便于仿真) =================
  localparam H_FRONT = 8;
  localparam H_SYNC  = 2;
  localparam H_BACK  = 8;
  localparam H_DISP  = 128;
  localparam H_TOTAL = H_FRONT + H_SYNC + H_BACK + H_DISP;

  localparam V_FRONT = 4;
  localparam V_SYNC  = 2;
  localparam V_BACK  = 6;
  localparam V_DISP  = 72;
  localparam V_TOTAL = V_FRONT + V_SYNC + V_BACK + V_DISP;

  wire        lcd_dclk, lcd_blank, lcd_sync, lcd_hs, lcd_vs, lcd_en;
  wire [47:0] lcd_rgb;
  wire        lcd_request;
  wire [11:0] lcd_xpos, lcd_ypos;
  reg  [47:0] lcd_data;

  lcd_driver #(
    .H_FRONT(H_FRONT), .H_SYNC(H_SYNC), .H_BACK(H_BACK), .H_DISP(H_DISP), .H_TOTAL(H_TOTAL),
    .V_FRONT(V_FRONT), .V_SYNC(V_SYNC), .V_BACK(V_BACK), .V_DISP(V_DISP), .V_TOTAL(V_TOTAL),
    .DATA_WIDTH(48)
  ) u_lcd (
    .clk(clk),
    .rst_n(rst_n),
    .lcd_dclk(lcd_dclk),
    .lcd_blank(lcd_blank),
    .lcd_sync(lcd_sync),
    .lcd_hs(lcd_hs),
    .lcd_vs(lcd_vs),
    .lcd_en(lcd_en),
    .lcd_rgb(lcd_rgb),
    .lcd_request(lcd_request),
    .lcd_xpos(lcd_xpos),
    .lcd_ypos(lcd_ypos),
    .lcd_data(lcd_data)
  );

  // ================= AE：从RGB取G分量近似亮度，转RAW10 =================
  wire [15:0] pix_g16   = lcd_rgb[31:16];
  wire [9:0]  pix_raw10 = {pix_g16[15:8], 2'b00};

  // 先做 vs 边沿检测（供后续 frame_start/frame_end 使用）
  reg vs_d1, vs_d2;
  always @(posedge lcd_dclk or negedge rst_n) begin
    if(!rst_n) begin
      vs_d1 <= 1'b0;
      vs_d2 <= 1'b0;
    end else begin
      vs_d1 <= lcd_vs;
      vs_d2 <= vs_d1;
    end
  end
  wire frame_start = (~vs_d2 &  vs_d1);  // vs 上升沿
  wire frame_end   = ( vs_d2 & ~vs_d1);  // vs 下降沿

  // ================= 像素源：每帧在黑/白之间切换，强触发AE =================
  reg frame_toggle;
  always @(posedge lcd_dclk or negedge rst_n) begin
    if(!rst_n) frame_toggle <= 1'b0;
    else if (frame_end) frame_toggle <= ~frame_toggle;
  end

  wire in_active = lcd_en;
  always @(*) begin
    if (lcd_request && in_active) begin
      if (frame_toggle)
        lcd_data = {16'hFFFF,16'hFFFF,16'hFFFF}; // 白
      else
        lcd_data = {16'h0000,16'h0000,16'h0000}; // 黑
    end else begin
      lcd_data = 48'h0;
    end
  end

  // ================= AE 输出到 I2C 主机 =================
  wire        i2c_config_done;
  wire [23:0] ae_cfg_data;
  wire        ae_cfg_valid;

  ae_min #(
    .FRAME_LENGTH_LINES(20'd1988),
    .SAMPLE_SHIFT(2),
	.TARGET(10'd32),      // 或者 10'd800
	.DEADBAND(10'd8),
    .STEP_LINES(16)
  ) u_ae (
    .config_clk(lcd_dclk),
    .rst_n(rst_n),
    .frame_start(frame_start),
    .frame_end(frame_end),
    .pix_valid(in_active),
    .pix_data(pix_raw10),
    .i2c_config_done(i2c_config_done),
    .config_data(ae_cfg_data),
    .config_data_valid(ae_cfg_valid)
  );

  // ================= I2C 总线（开漏接法） =================
  tri1 SDA;
  tri1 SCL;
  pullup(SDA);
  pullup(SCL);

  wire i2c_sclk;
  wire i2c_sdat_IN;
  wire i2c_sdat_OUT;
  wire i2c_sdat_OE;

  // 主机推挽SCL，开漏SDA
  assign SCL         = i2c_sclk;
  assign SDA         = i2c_sdat_OE ? 1'b0 : 1'bz; // 主机拉低 or 高阻
  assign i2c_sdat_IN = SDA;                       // 主机采样总线

  // ================= I2C 主机（端口完全匹配你的模块） =================
  reg  [8:0]  i2c_config_size = 9'd0; // 0：不跑初始化，直接 done
  wire [8:0]  i2c_config_index;
  reg  [31:0] i2c_config_data = 32'h0;

  i2c_timing_ctrl_16bit #(
    .CLK_FREQ(50_000_000),
    .I2C_FREQ(400_000)
  ) u_i2c (
    .clk(clk),
    .rst_n(rst_n),

    .i2c_sclk(i2c_sclk),
    .i2c_sdat_IN(i2c_sdat_IN),
    .i2c_sdat_OUT(i2c_sdat_OUT),
    .i2c_sdat_OE(i2c_sdat_OE),

    .i2c_config_size(i2c_config_size),
    .i2c_config_index(i2c_config_index),
    .i2c_config_data(i2c_config_data),
    .i2c_config_done(i2c_config_done),

    .config_clk(lcd_dclk),
    .config_data(ae_cfg_data),
    .config_data_valid(ae_cfg_valid)
  );

  // ================= 极简 A2020 I2C 从机（只ACK写并打印） =================
  i2c_slave_a2020_dummy u_cam (
    .rst_n (rst_n),
    .scl   (SCL),
    .sda   (SDA)
  );

  // ================= 仿真控制 =================
  initial begin
    // 若不需要VCD可以注释掉
    $dumpfile("tb_ae_i2c.vcd");
    $dumpvars(0, tb_ae_i2c);
    #(CLK_PERIOD_NS * H_TOTAL * V_TOTAL * 8); // 跑约8帧
    $finish;
  end

endmodule


// ============================================================
// 极简 I2C 从机模型：响应 0x6A(W)，吞 16b reg + 8b data 并打印
// ============================================================
module i2c_slave_a2020_dummy (
  input  wire rst_n,
  input  wire scl,
  inout  tri1  sda
);
  reg sda_oe = 1'b0;         // 1=拉低；0=高阻
  assign sda = sda_oe ? 1'b0 : 1'bz;

  reg sda_q, scl_q;
  always @(posedge scl or negedge rst_n) begin
    if(!rst_n) begin
      sda_q <= 1'b1;
      scl_q <= 1'b1;
    end else begin
      sda_q <= sda;
      scl_q <= scl;
    end
  end

  wire start_cond = (sda==1'b0 && sda_q==1'b1 && scl==1'b1); // SDA:1->0 while SCL=1
  wire stop_cond  = (sda==1'b1 && sda_q==1'b0 && scl==1'b1); // SDA:0->1 while SCL=1

  localparam S_IDLE=0, S_ADDR=1, S_ACKA=2, S_REGH=3, S_ACKH=4, S_REGL=5, S_ACKL=6, S_DATA=7, S_ACKD=8, S_WAITSTOP=9;
  reg [3:0] st = S_IDLE;
  reg [2:0] bitcnt = 3'd7;
  reg [7:0] shifter = 8'h00;
  reg [15:0] regaddr = 16'h0000;
  reg [7:0]  regdata = 8'h00;

  // 接收位（在SCL上升沿）
  always @(posedge scl or negedge rst_n) begin
    if(!rst_n) begin
      st <= S_IDLE;
      bitcnt <= 3'd7;
      shifter <= 8'h00;
      sda_oe <= 1'b0;
    end else begin
      case(st)
        S_IDLE:  if(start_cond) begin st <= S_ADDR; bitcnt <= 3'd7; end
        S_ADDR:  begin shifter[bitcnt] <= sda; if(bitcnt==0) st <= S_ACKA; else bitcnt <= bitcnt - 1'b1; end
        S_REGH:  begin shifter[bitcnt] <= sda; if(bitcnt==0) begin st <= S_ACKH; regaddr[15:8] <= {shifter[7:1], sda}; end else bitcnt <= bitcnt - 1'b1; end
        S_REGL:  begin shifter[bitcnt] <= sda; if(bitcnt==0) begin st <= S_ACKL; regaddr[7:0]  <= {shifter[7:1], sda}; end else bitcnt <= bitcnt - 1'b1; end
        S_DATA:  begin shifter[bitcnt] <= sda; if(bitcnt==0) begin st <= S_ACKD; regdata       <= {shifter[7:1], sda}; end else bitcnt <= bitcnt - 1'b1; end
        default: ;
      endcase
    end
  end

  // 在SCL低电平拉ACK
  always @(negedge scl or negedge rst_n) begin
    if(!rst_n) begin
      sda_oe <= 1'b0;
      st <= S_IDLE;
      bitcnt <= 3'd7;
    end else begin
      case(st)
        S_ACKA: begin
          // 匹配 7bit 地址 0x35（写地址 0x6A）
          if (shifter[7:1]==7'h35 && shifter[0]==1'b0) begin
            sda_oe <= 1'b1; st <= S_REGH; bitcnt <= 3'd7;
          end else begin
            sda_oe <= 1'b0; st <= S_WAITSTOP;
          end
        end
        S_ACKH: begin sda_oe <= 1'b1; st <= S_REGL; bitcnt <= 3'd7; end
        S_ACKL: begin sda_oe <= 1'b1; st <= S_DATA; bitcnt <= 3'd7; end
        S_ACKD: begin
          sda_oe <= 1'b1; st <= S_WAITSTOP;
          // 打印这次写入（如需多字节续写可自行扩展）
          $display("%0t I2C WR: reg[0x%04h] <= 0x%02h", $time, regaddr, regdata);
        end
        default: sda_oe <= 1'b0;
      endcase
      if (stop_cond) begin
        sda_oe <= 1'b0;
        st <= S_IDLE;
      end
    end
  end
endmodule
