// ae_min.v ���� �����Զ��ع⣨Linearģʽ��
// �������У�frame_start, frame_end, pix_valid, pix_data[9:0]��RAW10��
// �Լ���i2c_config_done, FRAME_LENGTH �������ɶ�ֵ�����ó�����
// ������config_clk���� config_data/config_data_valid���ӵ����� i2c ��������

module ae_min #(
  parameter [19:0] FRAME_LENGTH_LINES = 20'd1988,   // �����ֲ�ʾ��������ʵ��ֵ
  parameter integer SAMPLE_SHIFT = 2,               // �����ȣ�ÿ4��ȡ1��
  parameter integer TARGET = 184,                   // ����ƽ�����ȣ�0..1023��
  parameter integer DEADBAND = 12,                  // ����
  parameter integer STEP_LINES = 16                 // ÿ�ε�����������ż����
)(
  input  wire        config_clk,          // �� i2c ������һ��
  input  wire        rst_n,
  // ����ͼ�����ߣ�����ʱ��������ͬ���� config_clk����С���Ӽٶ�ͬ����
  input  wire        frame_start,
  input  wire        frame_end,
  input  wire        pix_valid,
  input  wire [9:0]  pix_data,

  // I2C ��ʼ�����ɱ�־������ i2c ��������
  input  wire        i2c_config_done,

  // ���� i2c_timing_ctrl_16bit �� FIFO дͨ��
  output reg  [23:0] config_data,
  output reg         config_data_valid
);

  // ===== 1) ͳ��ƽ�����ȣ������� =====
  reg [31:0] sum_luma = 0;
  reg [23:0] cnt_luma = 0;
  reg [1:0]  sample_cnt = 0;

  always @(posedge config_clk or negedge rst_n) begin
    if (!rst_n) begin
      sum_luma <= 0;
      cnt_luma <= 0;
      sample_cnt <= 0;
    end else begin
      if (frame_start) begin
        sum_luma <= 0;
        cnt_luma <= 0;
        sample_cnt <= 0;
      end else if (pix_valid) begin
        sample_cnt <= sample_cnt + 1'b1;
        if (sample_cnt == (1<<SAMPLE_SHIFT)-1) begin
          sum_luma <= sum_luma + pix_data; // 0..1023
          cnt_luma <= cnt_luma + 1'b1;
        end
      end
    end
  end

  // ===== 2) ��ǰ�ع�/�����Ĵ�����Ӱ��ֵ =====
  reg [19:0] shutter = 20'd200; // ��ֵ�����Ľű�������ż��
  reg [7:0]  gain    = 8'h00;   // 0dB

  // ===== 3) ��ÿ֡����ʱ������ -> ����дFIFO���������� =====
  reg [31:0] avg_luma = 0;
  reg        need_update = 1'b0;

  // �򵥵ġ��������С�״̬�������� 3/4 �� I2C д����
  reg [2:0]  wr_state = 0;
  localparam WR_IDLE = 3'd0,
             WR_SH0  = 3'd1,
             WR_SH1  = 3'd2,
             WR_SH2  = 3'd3,
             WR_GAIN = 3'd4;

  // Լ��/���빤�ߺ���
  function [19:0] clamp_shutter(input [19:0] s);
    reg [19:0] t;
  begin
    t = s;
    if (t[0]) t = t - 1; // ż������
    if (t < 20'd8) t = 20'd8;
    if (t > (FRAME_LENGTH_LINES - 20'd4)) t = FRAME_LENGTH_LINES - 20'd4;
    clamp_shutter = t;
  end
  endfunction

  localparam [7:0] GAIN_MAX = 8'h50; // �����Ȳ���24dB����ģ����������

  // ���� + ����д����
  always @(posedge config_clk or negedge rst_n) begin
    if (!rst_n) begin
      avg_luma <= 0;
      need_update <= 1'b0;
      wr_state <= WR_IDLE;
      config_data_valid <= 1'b0;
    end else begin
      config_data_valid <= 1'b0; // Ĭ�ϲ���

      // ���� ֡β������ƽ���������Ƿ����� ����
      if (frame_end && cnt_luma != 0) begin
        avg_luma <= sum_luma / cnt_luma; // �ͳɱ�����
        if (i2c_config_done) begin
          // ����
          if ($signed(TARGET) - $signed(sum_luma / cnt_luma) > $signed(DEADBAND)) begin
            // �������ȼ��ع⣬�ټ�����
            if (shutter + STEP_LINES <= (FRAME_LENGTH_LINES - 20'd4))
              shutter <= clamp_shutter(shutter + STEP_LINES);
            else if (gain < GAIN_MAX)
              gain <= gain + 1; // 0.3dBһ��
            need_update <= 1'b1;
          end else if ($signed(sum_luma / cnt_luma) - $signed(TARGET) > $signed(DEADBAND)) begin
            // �������Ƚ����棬�ٽ��ع�
            if (gain > 0)
              gain <= gain - 1;
            else
              shutter <= clamp_shutter(shutter - STEP_LINES);
            need_update <= 1'b1;
          end else begin
            need_update <= 1'b0; // �������ڲ�д
          end
        end
      end

      // ���� д�����У���Ҫʱ���� 3/4 ���� ����
      case (wr_state)
        WR_IDLE: begin
          if (need_update && i2c_config_done) begin
            wr_state <= WR_SH0;
          end
        end

        // д 0x3048 <= SHUTTER0[7:0]
        WR_SH0: begin
          config_data <= {8'h30, 8'h48, shutter[7:0]};
          config_data_valid <= 1'b1;
          wr_state <= WR_SH1;
        end

        // д 0x3049 <= SHUTTER0[15:8]
        WR_SH1: begin
          config_data <= {8'h30, 8'h49, shutter[15:8]};
          config_data_valid <= 1'b1;
          wr_state <= WR_SH2;
        end

        // д 0x304A <= SHUTTER0[19:16]����4λ��Ч��
        WR_SH2: begin
          config_data <= {8'h30, 8'h4A, {4'b0000, shutter[19:16]}};
          config_data_valid <= 1'b1;
          // ����ͬ�������棬�ٶ෢һ���������ؿ���
          if (need_update) begin
            wr_state <= WR_GAIN;
          end else begin
            wr_state <= WR_IDLE;
          end
        end

        // ��ѡ��д 0x3110 <= GAIN_0
        WR_GAIN: begin
          config_data <= {8'h31, 8'h10, gain};
          config_data_valid <= 1'b1;
          wr_state <= WR_IDLE;
          need_update <= 1'b0;
        end
      endcase
    end
  end

endmodule
