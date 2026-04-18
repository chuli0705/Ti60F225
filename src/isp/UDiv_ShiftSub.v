// ============================================================================
// UDiv_ShiftSub
// - �޷��Ŵ��г���������λ-������
// - ���� QUOT_BITS λ���̣�ÿλһ�ģ��� QUOT_BITS ��ʱ��
// - �ʺ�֡��/�м����ٿ���������
// ============================================================================
module UDiv_ShiftSub #(
    parameter integer DIVIDEND_BITS = 40,
    parameter integer DIVISOR_BITS  = 34,
    parameter integer QUOT_BITS     = 16
)(
    input  wire                          clk,
    input  wire                          rst_n,
    input  wire                          start,
    input  wire [DIVIDEND_BITS-1:0]      dividend,
    input  wire [DIVISOR_BITS-1:0]       divisor,
    output reg                           busy,
    output reg  [QUOT_BITS-1:0]          quotient,
    output reg                           valid
);
    reg [DIVIDEND_BITS-1:0] rem;         // �����Ĵ�
    reg [DIVISOR_BITS+QUOT_BITS-1:0] div_shift; // divisor << bit_idx
    reg [$clog2(QUOT_BITS+1)-1:0]    bit_idx;

    wire divisor_zero = (divisor == {DIVISOR_BITS{1'b0}});

    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            busy <= 1'b0; valid <= 1'b0; quotient <= 0;
            rem <= 0; div_shift <= 0; bit_idx <= 0;
        end else begin
            valid <= 1'b0;

            if (start && !busy) begin
                // ����
                busy     <= 1'b1;
                quotient <= {QUOT_BITS{1'b0}};
                rem      <= dividend;
                bit_idx  <= QUOT_BITS-1;
                // Ԥ�Ȱ� divisor ���Ƶ�����λ���룺����ǰ bit_idx
                div_shift <= ({{QUOT_BITS{1'b0}}, divisor} << (QUOT_BITS-1));
            end else if (busy) begin
                if (divisor_zero) begin
                    // ����Ϊ0����������ֵ
                    quotient <= {QUOT_BITS{1'b1}};
                    busy <= 1'b0;
                    valid <= 1'b1;
                end else begin
                    // �Ƚϼ���
                    if ({ { (DIVISOR_BITS+QUOT_BITS-DIVIDEND_BITS){1'b0} }, rem } >= div_shift) begin
                        // rem >= (divisor<<bit_idx)
                        rem <= rem - div_shift[DIVIDEND_BITS-1:0];
                        quotient[bit_idx] <= 1'b1;
                    end
                    // ��һλ
                    if (bit_idx == 0) begin
                        busy  <= 1'b0;
                        valid <= 1'b1;
                    end else begin
                        bit_idx  <= bit_idx - 1'b1;
                        div_shift <= (div_shift >> 1);
                    end
                end
            end
        end
    end
endmodule