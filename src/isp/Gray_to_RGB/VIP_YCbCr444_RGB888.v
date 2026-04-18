/*-----------------------------------------------------------------------
                                 \\\|///
                               \\  - -  //
                                (  @ @  )
+-----------------------------oOOo-(_)-oOOo-----------------------------+
CONFIDENTIAL IN CONFIDENCE
This confidential and proprietary software may be only used as authorized
by a licensing agreement from CrazyBingo (Thereturnofbingo).
In the event of publication, the following notice is applicable:
Copyright (C) 2011-20xx CrazyBingo Corporation
The entire notice above must be reproduced on all authorized copies.
Author              :       (adapted)
Technology blogs    :       www.crazyfpga.com
Email Address       :       crazyfpga@qq.com
Filename            :       YCbCr4442RGB888_Convert.v
Date                :       2025-11-03
Description         :       Convert the YCbCr444 format to RGB888 format.
Modification History    :
Date            By          Version         Change Description
=========================================================================
25/11/03        ChatGPT     1.0             Original
-----------------------------------------------------------------------*/ 

`timescale 1ns/1ns
module VIP_YCbCr444_RGB888
(
    //global clock
    input               clk,                //cmos video pixel clock
    input               rst_n,              //global reset

    //Image data prepared to be processed
    input               per_img_vsync,      //Prepared Image data vsync valid signal
    input               per_img_href,       //Prepared Image data href vaild signal
    input       [7:0]   per_img_Y,          //Prepared Image Y data to be processed
    input       [7:0]   per_img_Cb,         //Prepared Image Cb data to be processed
    input       [7:0]   per_img_Cr,         //Prepared Image Cr data to be processed

    //Image data has been processed
    output              post_img_vsync,     //Processed Image data vsync valid signal
    output              post_img_href,      //Processed Image data href vaild signal
    output      [7:0]   post_img_red,       //Processed Image red output
    output      [7:0]   post_img_green,     //Processed Image green output
    output      [7:0]   post_img_blue       //Processed Image blue output
);

/*********************************************
BT.601 full/PC range (Y,Cb,Cr are 0~255):
    R = Y + 1.402   * (Cr - 128)
    G = Y - 0.344136* (Cb - 128) - 0.714136*(Cr - 128)
    B = Y + 1.772   * (Cb - 128)

Fixed-point with 8-bit shift (>>8):
    R = (Y<<8) + 359*(Cr-128) >> 8
    G = (Y<<8) -  88*(Cb-128) - 183*(Cr-128) >> 8
    B = (Y<<8) + 454*(Cb-128) >> 8
**********************************************/

    // ---------- Utility: saturate to 8 bits ----------
    function [7:0] clip8;
        input signed [18:0] v;      // value with 8 fractional bits
        reg signed [18:0] vmax;
        begin
            vmax   = 19'sd65280;    // 255 << 8
            if (v[18])              // negative
                clip8 = 8'd0;
            else if (v > vmax)      // > 255.0
                clip8 = 8'd255;
            else
                clip8 = v[15:8];    // truncate fractional part
        end
    endfunction

//--------------------------------------------------
//Step 1: precompute scaled deltas and Y*256
// Using signed math to handle negative (Cb/Cr - 128)
    wire signed [8:0]  diff_cb = {1'b0, per_img_Cb} - 9'sd128;
    wire signed [8:0]  diff_cr = {1'b0, per_img_Cr} - 9'sd128;

    reg  signed [17:0] cr_x359;   // (Cr-128)*359
    reg  signed [17:0] cb_x454;   // (Cb-128)*454
    reg  signed [17:0] cb_x88;    // (Cb-128)*88
    reg  signed [17:0] cr_x183;   // (Cr-128)*183
    reg  signed [18:0] y_x256;    // Y*256

    always @(posedge clk) begin
        cr_x359 <= diff_cr * 9'sd359;
        cb_x454 <= diff_cb * 9'sd454;
        cb_x88  <= diff_cb * 9'sd88;
        cr_x183 <= diff_cr * 9'sd183;
        y_x256  <= {1'b0, per_img_Y, 8'd0}; // 19-bit signed, non-negative
    end

//--------------------------------------------------
//Step 2: combine to R/G/B with 8 fractional bits kept
    reg signed [18:0] r_tmp;
    reg signed [18:0] g_tmp;
    reg signed [18:0] b_tmp;

    always @(posedge clk) begin
        r_tmp <= y_x256 + cr_x359;
        g_tmp <= y_x256 - cb_x88 - cr_x183;
        b_tmp <= y_x256 + cb_x454;
    end

//--------------------------------------------------
//Step 3: clip to 0~255 and drop fraction
    reg [7:0] img_red_r1;
    reg [7:0] img_green_r1;
    reg [7:0] img_blue_r1;

    always @(posedge clk) begin
        img_red_r1   <= clip8(r_tmp);
        img_green_r1 <= clip8(g_tmp);
        img_blue_r1  <= clip8(b_tmp);
    end

//------------------------------------------
//lag 3 clocks signal sync (to match pipeline)
    reg [2:0] per_img_vsync_r;
    reg [2:0] per_img_href_r;   

    always @(posedge clk or negedge rst_n)
    begin
        if(!rst_n) begin
            per_img_vsync_r <= 3'd0;
            per_img_href_r  <= 3'd0;
        end else begin
            per_img_vsync_r <= {per_img_vsync_r[1:0], per_img_vsync};
            per_img_href_r  <= {per_img_href_r[1:0],  per_img_href};
        end
    end

    assign post_img_vsync = per_img_vsync_r[2];
    assign post_img_href  = per_img_href_r[2];
    assign post_img_red   = post_img_href ? img_red_r1   : 8'd0;
    assign post_img_green = post_img_href ? img_green_r1 : 8'd0;
    assign post_img_blue  = post_img_href ? img_blue_r1  : 8'd0;

endmodule
