module Matrix_Generate_5X5_8Bit
#(
    parameter   [10:0]  IMG_HDISP = 11'd640,            //  640*480
    parameter   [10:0]  IMG_VDISP = 11'd480,
    parameter   [10:0]  DELAY_NUM = 11'd10,             //  Interval period from the penultimate row to the last row
    parameter   [10:0]  FIFO_DEPTH = 11'd2048           //  ★修复：FIFO深度参数化，默认2048
)
(
    //  global clock & reset
    input  wire                 clk                     ,
    input  wire                 rst_n                   ,
    
    //  Image data prepared to be processed
    input  wire                 per_img_vsync           ,   //  Prepared Image data vsync valid signal
    input  wire                 per_img_href            ,   //  Prepared Image data href vaild  signal
    input  wire     [7:0]       per_img_gray            ,   //  Prepared Image brightness input
    
    //  Image data has been processed
    output wire                 matrix_img_vsync        ,   //  processed Image data vsync valid signal
    output wire                 matrix_img_href         ,   //  processed Image data href vaild  signal
    output wire                 matrix_top_edge_flag    ,   //  processed Image top edge
    output wire                 matrix_bottom_edge_flag ,   //  processed Image bottom edge
    output wire                 matrix_left_edge_flag   ,   //  processed Image left edge
    output wire                 matrix_right_edge_flag  ,   //  processed Image right edge
    output reg      [7:0]       matrix_p11              ,   //  5X5 Matrix output
    output reg      [7:0]       matrix_p12              ,
    output reg      [7:0]       matrix_p13              ,
    output reg      [7:0]       matrix_p14              ,
    output reg      [7:0]       matrix_p15              ,
    output reg      [7:0]       matrix_p21              ,
    output reg      [7:0]       matrix_p22              ,
    output reg      [7:0]       matrix_p23              ,
    output reg      [7:0]       matrix_p24              ,
    output reg      [7:0]       matrix_p25              ,
    output reg      [7:0]       matrix_p31              ,  
    output reg      [7:0]       matrix_p32              ,
    output reg      [7:0]       matrix_p33              ,
    output reg      [7:0]       matrix_p34              ,
    output reg      [7:0]       matrix_p35              ,
    output reg      [7:0]       matrix_p41              ,
    output reg      [7:0]       matrix_p42              ,
    output reg      [7:0]       matrix_p43              ,
    output reg      [7:0]       matrix_p44              ,
    output reg      [7:0]       matrix_p45              ,
    output reg      [7:0]       matrix_p51              ,
    output reg      [7:0]       matrix_p52              ,
    output reg      [7:0]       matrix_p53              ,
    output reg      [7:0]       matrix_p54              ,
    output reg      [7:0]       matrix_p55              
);
//----------------------------------------------------------------------
//  href & vsync counter
reg             [10:0]          hcnt;

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
        hcnt <= 11'b0;
    else
    begin
        if(per_img_href == 1'b1)
            hcnt <= hcnt + 1'b1;
        else
            hcnt <= 11'b0;
    end
end

reg                             per_img_href_dly;

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
        per_img_href_dly <= 1'b0;
    else
        per_img_href_dly <= per_img_href;
end

wire img_href_neg = ~per_img_href & per_img_href_dly;       //  falling edge of per_img_href

reg             [10:0]          vcnt;

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
        vcnt <= 11'b0;
    else
    begin
        if(per_img_vsync == 1'b0)
            vcnt <= 11'b0;
        else if(img_href_neg == 1'b1)
            vcnt <= vcnt + 1'b1;
        else
            vcnt <= vcnt;
    end
end

//----------------------------------------------------------------------
//  two fifo for raw data buffer
reg             [11:0]          extend_last_two_row_cnt;

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
        extend_last_two_row_cnt <= 12'b0;
    else
    begin
        if((per_img_href == 1'b1)&&(vcnt == IMG_VDISP - 1'b1)&&(hcnt == IMG_HDISP - 1'b1))
            extend_last_two_row_cnt <= 12'd1;
        else if((extend_last_two_row_cnt > 12'b0)&&(extend_last_two_row_cnt < {DELAY_NUM,1'b0} + {IMG_HDISP,1'b0}))
            extend_last_two_row_cnt <= extend_last_two_row_cnt + 1'b1;
        else
            extend_last_two_row_cnt <= 12'b0;
    end
end

wire extend_2nd_last_row_en = (extend_last_two_row_cnt > DELAY_NUM)&(extend_last_two_row_cnt <= DELAY_NUM + IMG_HDISP) ? 1'b1 : 1'b0;
wire extend_1st_last_row_en = (extend_last_two_row_cnt > {DELAY_NUM,1'b0} + IMG_HDISP) ? 1'b1 : 1'b0;

wire                            fifo1_wenb;
wire            [7:0]           fifo1_wdata;
wire                            fifo1_renb;
wire            [7:0]           fifo1_rdata;

wire                            fifo2_wenb;
wire            [7:0]           fifo2_wdata;
wire                            fifo2_renb;
wire            [7:0]           fifo2_rdata;

wire                            fifo3_wenb;
wire            [7:0]           fifo3_wdata;
wire                            fifo3_renb;
wire            [7:0]           fifo3_rdata;

wire                            fifo4_wenb;
wire            [7:0]           fifo4_wdata;
wire                            fifo4_renb;
wire            [7:0]           fifo4_rdata;

assign fifo1_wenb  = per_img_href;
assign fifo1_wdata = per_img_gray;
assign fifo1_renb  = per_img_href & (vcnt > 11'd0) | extend_2nd_last_row_en;

assign fifo2_wenb  = per_img_href & (vcnt > 11'd0) | extend_2nd_last_row_en;
assign fifo2_wdata = fifo1_rdata;
assign fifo2_renb  = per_img_href & (vcnt > 11'd1) | extend_2nd_last_row_en | extend_1st_last_row_en;

assign fifo3_wenb  = per_img_href & (vcnt > 11'd1) | extend_2nd_last_row_en;
assign fifo3_wdata = fifo2_rdata;
assign fifo3_renb  = per_img_href & (vcnt > 11'd2) | extend_2nd_last_row_en | extend_1st_last_row_en;

assign fifo4_wenb  = per_img_href & (vcnt > 11'd2) | extend_2nd_last_row_en;
assign fifo4_wdata = fifo3_rdata;
assign fifo4_renb  = per_img_href & (vcnt > 11'd3) | extend_2nd_last_row_en | extend_1st_last_row_en;

// ★修复：使用参数化的FIFO深度
sync_fifo
#(
    .C_FIFO_WIDTH   (8          ),
    .C_FIFO_DEPTH   (FIFO_DEPTH )   // ★改为参数
)
u1_sync_fifo
(
    .rst        (~rst_n     ),
    .clk        (clk        ),
    
    .wr_en      (fifo1_wenb ),
    .din        (fifo1_wdata), 
    .full       (           ),
    
    .rd_en      (fifo1_renb ),
    .dout       (fifo1_rdata),
    .empty      (           ),
    .data_count (           )
);

sync_fifo
#(
    .C_FIFO_WIDTH   (8          ),
    .C_FIFO_DEPTH   (FIFO_DEPTH )   // ★改为参数
)
u2_sync_fifo
(
    .rst        (~rst_n     ),
    .clk        (clk        ),
    
    .wr_en      (fifo2_wenb ),
    .din        (fifo2_wdata), 
    .full       (           ),
    
    .rd_en      (fifo2_renb ),
    .dout       (fifo2_rdata),
    .empty      (           ),
    .data_count (           )
);

sync_fifo
#(
    .C_FIFO_WIDTH   (8          ),
    .C_FIFO_DEPTH   (FIFO_DEPTH )   // ★改为参数
)
u3_sync_fifo
(
    .rst        (~rst_n     ),
    .clk        (clk        ),
    
    .wr_en      (fifo3_wenb ),
    .din        (fifo3_wdata), 
    .full       (           ),
    
    .rd_en      (fifo3_renb ),
    .dout       (fifo3_rdata),
    .empty      (           ),
    .data_count (           )
);

sync_fifo
#(
    .C_FIFO_WIDTH   (8          ),
    .C_FIFO_DEPTH   (FIFO_DEPTH )   // ★改为参数
)
u4_sync_fifo
(
    .rst        (~rst_n     ),
    .clk        (clk        ),
    
    .wr_en      (fifo4_wenb ),
    .din        (fifo4_wdata), 
    .full       (           ),
    
    .rd_en      (fifo4_renb ),
    .dout       (fifo4_rdata),
    .empty      (           ),
    .data_count (           )
);

//----------------------------------------------------------------------
//  shift register to produce 5*5 matrix
reg             [7:0]           row1 [0:4];
reg             [7:0]           row2 [0:4];
reg             [7:0]           row3 [0:4];
reg             [7:0]           row4 [0:4];
reg             [7:0]           row5 [0:4];

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
    begin
        row1[0] <= 8'b0;
        row1[1] <= 8'b0;
        row1[2] <= 8'b0;
        row1[3] <= 8'b0;
        row1[4] <= 8'b0;
        
        row2[0] <= 8'b0;
        row2[1] <= 8'b0;
        row2[2] <= 8'b0;
        row2[3] <= 8'b0;
        row2[4] <= 8'b0;
        
        row3[0] <= 8'b0;
        row3[1] <= 8'b0;
        row3[2] <= 8'b0;
        row3[3] <= 8'b0;
        row3[4] <= 8'b0;
        
        row4[0] <= 8'b0;
        row4[1] <= 8'b0;
        row4[2] <= 8'b0;
        row4[3] <= 8'b0;
        row4[4] <= 8'b0;
        
        row5[0] <= 8'b0;
        row5[1] <= 8'b0;
        row5[2] <= 8'b0;
        row5[3] <= 8'b0;
        row5[4] <= 8'b0;
    end
    else if(per_img_href | extend_2nd_last_row_en | extend_1st_last_row_en)
    begin
        row1[4] <= row1[3];
        row1[3] <= row1[2];
        row1[2] <= row1[1];
        row1[1] <= row1[0];
        row1[0] <= per_img_gray;
        
        row2[4] <= row2[3];
        row2[3] <= row2[2];
        row2[2] <= row2[1];
        row2[1] <= row2[0];
        row2[0] <= fifo1_rdata;
        
        row3[4] <= row3[3];
        row3[3] <= row3[2];
        row3[2] <= row3[1];
        row3[1] <= row3[0];
        row3[0] <= fifo2_rdata;
        
        row4[4] <= row4[3];
        row4[3] <= row4[2];
        row4[2] <= row4[1];
        row4[1] <= row4[0];
        row4[0] <= fifo3_rdata;
        
        row5[4] <= row5[3];
        row5[3] <= row5[2];
        row5[2] <= row5[1];
        row5[1] <= row5[0];
        row5[0] <= fifo4_rdata;
    end
    else
    begin
        row1[0] <= row1[0];
        row1[1] <= row1[1];
        row1[2] <= row1[2];
        row1[3] <= row1[3];
        row1[4] <= row1[4];
        
        row2[0] <= row2[0];
        row2[1] <= row2[1];
        row2[2] <= row2[2];
        row2[3] <= row2[3];
        row2[4] <= row2[4];
        
        row3[0] <= row3[0];
        row3[1] <= row3[1];
        row3[2] <= row3[2];
        row3[3] <= row3[3];
        row3[4] <= row3[4];
        
        row4[0] <= row4[0];
        row4[1] <= row4[1];
        row4[2] <= row4[2];
        row4[3] <= row4[3];
        row4[4] <= row4[4];
        
        row5[0] <= row5[0];
        row5[1] <= row5[1];
        row5[2] <= row5[2];
        row5[3] <= row5[3];
        row5[4] <= row5[4];
    end
end

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
    begin
        matrix_p11 <= 8'b0;
        matrix_p12 <= 8'b0;
        matrix_p13 <= 8'b0;
        matrix_p14 <= 8'b0;
        matrix_p15 <= 8'b0;
        matrix_p21 <= 8'b0;
        matrix_p22 <= 8'b0;
        matrix_p23 <= 8'b0;
        matrix_p24 <= 8'b0;
        matrix_p25 <= 8'b0;
        matrix_p31 <= 8'b0;
        matrix_p32 <= 8'b0;
        matrix_p33 <= 8'b0;
        matrix_p34 <= 8'b0;
        matrix_p35 <= 8'b0;
        matrix_p41 <= 8'b0;
        matrix_p42 <= 8'b0;
        matrix_p43 <= 8'b0;
        matrix_p44 <= 8'b0;
        matrix_p45 <= 8'b0;
        matrix_p51 <= 8'b0;
        matrix_p52 <= 8'b0;
        matrix_p53 <= 8'b0;
        matrix_p54 <= 8'b0;
        matrix_p55 <= 8'b0;
    end
    else
    begin
        matrix_p11 <= row1[4];
        matrix_p12 <= row1[3];
        matrix_p13 <= row1[2];
        matrix_p14 <= row1[1];
        matrix_p15 <= row1[0];
        matrix_p21 <= row2[4];
        matrix_p22 <= row2[3];
        matrix_p23 <= row2[2];
        matrix_p24 <= row2[1];
        matrix_p25 <= row2[0];
        matrix_p31 <= row3[4];
        matrix_p32 <= row3[3];
        matrix_p33 <= row3[2];
        matrix_p34 <= row3[1];
        matrix_p35 <= row3[0];
        matrix_p41 <= row4[4];
        matrix_p42 <= row4[3];
        matrix_p43 <= row4[2];
        matrix_p44 <= row4[1];
        matrix_p45 <= row4[0];
        matrix_p51 <= row5[4];
        matrix_p52 <= row5[3];
        matrix_p53 <= row5[2];
        matrix_p54 <= row5[1];
        matrix_p55 <= row5[0];
    end
end

//----------------------------------------------------------------------
//  edge flag
reg                             matrix_img_vsync_r;
reg                             matrix_img_href_r;
reg                             matrix_top_edge_flag_r;
reg                             matrix_bottom_edge_flag_r;
reg                             matrix_left_edge_flag_r;
reg                             matrix_right_edge_flag_r;

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
    begin
        matrix_img_vsync_r <= 1'b0;
        matrix_img_href_r <= 1'b0;
    end
    else
    begin
        matrix_img_vsync_r <= per_img_vsync;
        matrix_img_href_r <= per_img_href | extend_2nd_last_row_en | extend_1st_last_row_en;
    end
end

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
    begin
        matrix_top_edge_flag_r <= 1'b0;
        matrix_bottom_edge_flag_r <= 1'b0;
    end
    else
    begin
        matrix_top_edge_flag_r <= (vcnt < 11'd2) ? 1'b1 : 1'b0;
        matrix_bottom_edge_flag_r <= (vcnt >= IMG_VDISP - 11'd2) | (extend_2nd_last_row_en | extend_1st_last_row_en) ? 1'b1 : 1'b0;
    end
end

always @(posedge clk or negedge rst_n)
begin
    if(!rst_n)
    begin
        matrix_left_edge_flag_r <= 1'b0;
        matrix_right_edge_flag_r <= 1'b0;
    end
    else
    begin
        matrix_left_edge_flag_r <= (hcnt < 11'd2) ? 1'b1 : 1'b0;
        matrix_right_edge_flag_r <= (hcnt >= IMG_HDISP - 11'd2) ? 1'b1 : 1'b0;
    end
end

assign matrix_img_vsync = matrix_img_vsync_r;
assign matrix_img_href = matrix_img_href_r;
assign matrix_top_edge_flag = matrix_top_edge_flag_r;
assign matrix_bottom_edge_flag = matrix_bottom_edge_flag_r;
assign matrix_left_edge_flag = matrix_left_edge_flag_r;
assign matrix_right_edge_flag = matrix_right_edge_flag_r;

endmodule