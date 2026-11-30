/*
 * SPACE RUN - Tiny Tapeout VGA game (sky130, 1x1 tile)
 *
 * A spaceship seen from behind flies toward the vanishing point in the
 * middle of the screen. It never moves forward; the stars stream outward
 * past it instead. Asteroids come out of the centre and grow as they
 * approach. Steer left / right to dodge them.
 *
 *   Clock   : 25.175 MHz (one pixel per clock), 640x480 @ 60 Hz
 *   Video   : TinyVGA PMOD on uo_out (2 bits per colour)
 *   Inputs  : ui_in[0] = left, ui_in[1] = right (buttons / switches)
 *             ui_in[4..6] = Tiny Tapeout Gamepad PMOD (D-pad left/right)
 *
 * Built to fit one tile:
 *   - no multipliers; perspective = things grow by a fraction of themselves
 *   - the moving stars are computed from the beam position, not stored:
 *     each 16x16 cell may hold a star that drifts outward, faster the
 *     further the cell is from the centre
 *   - the ship is drawn in small 8-bit local coordinates
 *   - no >>> anywhere (the JS-based VGA playground gets it wrong)
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_space_run (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    // Area switches: set to 0 to save space if the tile is too full
    localparam USE_BANKING = 0;   // ship tilts while steering   (+~340 um2, try it on 1x2)
    localparam USE_STARS   = 1;   // moving star field           (~1000 um2)
    localparam USE_GAMEPAD = 0;   // Gamepad PMOD on ui_in[4..6] (+~450 um2)
    localparam USE_SCORE   = 0;   // yellow score bar            (+~420 um2)

    wire rst = ~rst_n;

    // ------------------------------------------------------------------
    // VGA timing 640x480: 800 x 525, negative syncs
    // ------------------------------------------------------------------
    reg [9:0] hc, vc;
    always @(posedge clk) begin
        if (rst) begin
            hc <= 0;
            vc <= 0;
        end else if (hc == 10'd799) begin
            hc <= 0;
            vc <= (vc == 10'd524) ? 10'd0 : vc + 10'd1;
        end else begin
            hc <= hc + 10'd1;
        end
    end

    wire visible = (hc < 10'd640) && (vc < 10'd480);
    wire hsync   = ~((hc >= 10'd656) && (hc < 10'd752));
    wire vsync   = ~((vc >= 10'd490) && (vc < 10'd492));

    // beam position relative to the screen centre
    // (10-bit signed is enough: -320..479 / -240..284)
    wire [9:0] hx = hc - 10'd320;
    wire [9:0] vy = vc - 10'd240;

    wire frame_tick = (vc == 10'd481) && (hc == 10'd0);

    // ------------------------------------------------------------------
    // Inputs: plain buttons + Gamepad PMOD (only left/right are kept)
    // ------------------------------------------------------------------
    reg [2:0] gp_latch, gp_clk;
    reg [1:0] gp_data;
    reg [5:0] gp_shift;
    reg [1:0] gp_lr;
    always @(posedge clk) begin
        if (rst) begin
            gp_latch <= 0; gp_clk <= 0; gp_data <= 0;
            gp_shift <= 0; gp_lr <= 0;
        end else begin
            gp_latch <= {gp_latch[1:0], ui_in[4]};
            gp_clk   <= {gp_clk[1:0],   ui_in[5]};
            gp_data  <= {gp_data[0],    ui_in[6]};
            if (gp_clk[1] & ~gp_clk[2])     gp_shift <= {gp_shift[4:0], gp_data[1]};
            if (gp_latch[1] & ~gp_latch[2]) gp_lr    <= gp_shift[5:4];   // {left, right}
        end
    end
    // (no pad connected reads as all ones = both held, which the steering ignores)
    // (buttons are only looked at once per frame, so no synchronizer needed)
    wire mv_l = ui_in[0] | ((USE_GAMEPAD != 0) & gp_lr[1]);
    wire mv_r = ui_in[1] | ((USE_GAMEPAD != 0) & gp_lr[0]);

    // ------------------------------------------------------------------
    // Random numbers
    // ------------------------------------------------------------------
    reg [9:0] lfsr;                // x^10 + x^7 + 1
    always @(posedge clk)
        if (rst) lfsr <= 10'h2E1;
        else     lfsr <= {1'b0, lfsr[9:1]} ^ (lfsr[0] ? 10'h240 : 10'h000);

    // ------------------------------------------------------------------
    // Game state
    // ------------------------------------------------------------------
    reg [9:0] ship_off;            // ship x relative to the screen centre (signed)
    reg [1:0] tilt;                // 01 banking right, 11 banking left
    reg [1:0] lives;
    reg [4:0] score;
    reg [5:0] hit_timer;           // blink after a hit / wait after game over
    reg       game_over;
    reg [5:0] frame_cnt;
    reg [12:0] rock_x;             // signed, 3 fraction bits, relative to centre
    reg [10:0] rock_y;             // 3 fraction bits, below centre

    // ==================================================================
    //  MOVING STARS (no storage)
    //  Fold the screen into one quadrant, cut it into 16x16 cells and hash
    //  each cell. Some cells hold a star; its spot inside the cell slides
    //  outward with time, faster in outer cells -> stars stream from the
    //  centre and speed up toward the edges.
    // ==================================================================
    wire [8:0] ax = hx[9] ? ~hx[8:0] : hx[8:0];     // |x| (0..319)
    wire [7:0] ay = vy[9] ? ~vy[7:0] : vy[7:0];     // |y| (0..239)
    wire [10:0] mcell = {hx[9], vy[9], ax[8:4], ay[7:4]};
    wire [10:0] m1 = mcell ^ {mcell[6:0], mcell[10:7]} ^ 11'h5A3;
    wire [10:0] m2 = m1 ^ {m1[2:0], m1[10:3]};
    wire [3:0] offx = (ax[8] | ax[7]) ? frame_cnt[3:0] : ax[6] ? frame_cnt[4:1] : frame_cnt[5:2];
    wire [3:0] offy = (ay[7] | ay[6]) ? frame_cnt[3:0] : ay[5] ? frame_cnt[4:1] : frame_cnt[5:2];
    wire mstar   = (USE_STARS != 0) && (m2[10:8] == 3'b101) &&
                   (ax[3:0] == m2[3:0] + offx) && (ay[3:0] == m2[7:4] + offy);
    wire mbright = ax[8] | ax[7] | ay[7];

    // ==================================================================
    //  ASTEROID
    //  Spawns at (target/32, 5 px) and grows by 1/16 of itself each frame,
    //  so it travels in a straight line out of the centre and reaches
    //  `target` at the ship row (160 px below centre) about a second later.
    // ==================================================================
    wire [12:0] nux = rock_x + {{4{rock_x[12]}}, rock_x[12:4]};
    wire [10:0] nuy = rock_y + {4'd0, rock_y[10:4]} + 11'd1;
    wire rk_cross = (rock_y < 11'd1280) && (nuy >= 11'd1280);
    // collision: |rock x at ship row - ship x| < 50
    wire [9:0] rdiff  = rock_x[12:3] - ship_off;
    wire [9:0] radiff = rdiff[9] ? ~rdiff : rdiff;
    wire coll  = rk_cross && !game_over && (hit_timer == 0) && (radiff < 10'd50);
    wire gone  = coll || (nuy >= 11'd1900);   // (stays below 2048: no wrap)
    // respawn target / 4: half the time near the player (XOR noise, no adder),
    // otherwise anywhere in +-256 px
    wire [8:0] target4 = lfsr[9] ? {ship_off[9], ship_off[9:6], ship_off[5:2] ^ lfsr[3:0]}
                                 : {lfsr[8], lfsr[8], lfsr[8:2]};

    // drawing: octagon, lit from the top-left
    wire [9:0]  rxp = rock_x[12:3];               // signed px
    wire [7:0]  ryp = rock_y[10:3];
    wire [5:0]  r   = {1'b0, ryp[7:3]} + {2'b00, ryp[7:4]};
    wire [9:0]  dx  = hx - rxp;
    wire [9:0]  dy  = vy - {2'b00, ryp};
    wire [9:0]  adx = dx[9] ? ~dx : dx;
    wire [9:0]  ady = dy[9] ? ~dy : dy;
    wire        rsmall = (adx[9:6] == 0) && (ady[9:6] == 0);
    wire [5:0]  rc   = r - {2'b00, r[5:2]};            // 3/4 r: corners beyond this are cut
    wire rock_on  = rsmall && (adx[5:0] <= r) && (ady[5:0] <= r) &&
                    !((adx[5:0] > rc) && (ady[5:0] > rc));
    wire [5:0] rock_col = (dx[9] & dy[9])     ? 6'b11_10_01 :     // lit quarter
                          (~dx[9] & ~dy[9])   ? 6'b01_00_00 :     // shadow quarter
                                                6'b10_01_00;

    // ==================================================================
    //  SPACESHIP seen from behind, drawn in local 8-bit coordinates:
    //  a = |x - ship x| (0..91), Y = row inside the ship box.
    //  Part centres sit on multiples of 16 (canopy row 48, engines at
    //  a = 8 / row 96, wing base row 80) so "distance from centre" is
    //  just bit-picking instead of a subtractor.
    //  Light comes from the top-left: left-facing surfaces are brighter.
    // ==================================================================
    wire [9:0]  sdx  = hx - ship_off;
    wire        left = sdx[9];
    wire [9:0]  asdx = left ? ~sdx : sdx;
    wire        near = (asdx[9:7] == 0) && (asdx[6:0] < 7'd92) && (vc >= 10'd346) && (vc < 10'd462);
    wire [6:0]  a    = asdx[6:0];
    wire [7:0]  y0   = vc[7:0] - 8'd76;                 // vc - 332 (low bits suffice inside the box)
    wire [7:0]  shr  = {{3{sdx[9]}}, sdx[7:3]};        // x / 8 for banking shear
    wire [7:0]  shs  = (USE_BANKING != 0 && tilt[0]) ? (tilt[1] ? shr : ~shr) : 8'd0;  // +shr left, ~-shr right
    wire [7:0]  Y    = y0 + shs;
    wire        a_lo = (a[6:4] == 3'd0);                // a < 16

    // fuselage (rows 24..100), narrowing toward the vanishing point
    wire [6:0] hw  = {1'b0, Y[7:2]} - 7'd3;
    wire fus     = (Y >= 8'd24) && (Y <= 8'd100) && (a <= hw);
    wire fus_out = (a > {1'b0, hw[6:1]});
    wire spine   = (a <= 7'd1);
    wire stripe  = (Y[7:2] == 6'd19);                  // rows 76..79

    // canopy: diamond around row 48 (rows 32..63)
    wire [3:0] acpy = Y[4] ? Y[3:0] : ~Y[3:0];          // |Y - 48|
    wire [5:0] cpd  = {1'b0, a[3:0], 1'b0} + {2'b00, acpy};
    wire cockpit = (Y[7:5] == 3'd1) && a_lo && (cpd <= 6'd16);
    wire glare   = left && !Y[4];                       // lit upper-left half of the glass

    // twin engine bells at a = 8, row 96 (rows 80..111)
    wire [2:0] ndx  = a[3] ? a[2:0] : ~a[2:0];          // |a - 8|
    wire [3:0] ndy  = Y[4] ? ~Y[3:0] : Y[3:0];          // |Y - 96|
    wire [3:0] nsum = {1'b0, ndx} + {1'b0, ndy[2:0]};
    wire eng_box  = a_lo && ((Y[7:4] == 4'd5) || (Y[7:4] == 4'd6)) && !ndy[3];
    wire eng_hot  = eng_box && (nsum <= 4'd6);
    wire eng_core = eng_box && (nsum <= 4'd2);

    // swept wings: top edge at row 80 + a/4 (rows 80..111)
    wire [4:0] yw   = {Y[5], Y[3:0]};                   // Y - 80
    wire [4:0] wy   = yw - a[6:2];                      // rows below the wing's top edge
    wire wing     = (a > 7'd8) && (a <= 7'd84) && (Y[7:6] == 2'b01) && (Y[5] ^ Y[4]) &&
                    (yw >= a[6:2]) && (wy <= 5'd9 - {2'd0, a[6:4]});
    wire wing_top = (wy <= 5'd3);
    wire wing_tip = (a >= 7'd74);

    // grey surfaces: one 2-bit brightness, drawn as grey (L,L,L)
    wire [1:0] lum = fus  ? (spine ? 2'd3 : fus_out ? (left ? 2'd3 : 2'd1) : 2'd2)
                          : (wing_top ? (left ? 2'd3 : 2'd2) : (left ? 2'd2 : 2'd1));
    wire red_part = (fus && stripe) || (wing && !fus && wing_tip);

    reg [5:0] ship_col;   // RRGGBB
    reg       ship_on;
    always @* begin
        ship_on  = near && (cockpit || eng_hot || fus || wing);
        if (cockpit)       ship_col = glare ? 6'b01_10_11 : 6'b00_01_10;
        else if (eng_core) ship_col = frame_cnt[1] ? 6'b11_11_10 : 6'b11_11_01;
        else if (eng_hot)  ship_col = 6'b11_10_00;
        else if (red_part) ship_col = (left || fus) ? {1'b1, left, 4'b0000} : 6'b00_11_00;  // stripe / nav lights
        else               ship_col = {lum, lum, lum};
        if (hit_timer != 0 && hit_timer[2] && !game_over) ship_on = 1'b0;   // blink after a hit
        if (game_over) ship_col = {ship_col[5:4], 4'b0000};                // burnt red
    end

    // ==================================================================
    //  Game logic, once per frame
    // ==================================================================
    always @(posedge clk) begin
        if (rst) begin
            ship_off  <= 10'd0;
            tilt      <= 2'b00;
            lives     <= 2'd3;
            score     <= 5'd0;
            hit_timer <= 6'd0;
            game_over <= 1'b0;
            frame_cnt <= 6'd0;
            rock_x    <= 13'd0;
            rock_y    <= 11'd40;
        end else if (frame_tick) begin
            frame_cnt <= frame_cnt + 6'd1;

            // --- asteroid ---
            if (gone) begin
                rock_x <= {{4{target4[8]}}, target4};
                rock_y <= 11'd40;
            end else begin
                rock_x <= nux;
                rock_y <= nuy;
            end

            if (!game_over && mv_l && !mv_r) begin
                tilt <= 2'b11;
                if (!ship_off[9] || ship_off > 10'h31C) ship_off <= ship_off - 10'd7;   // > -228
            end else if (!game_over && mv_r && !mv_l) begin
                tilt <= 2'b01;
                if (ship_off[9] || ship_off < 10'd228)  ship_off <= ship_off + 10'd7;
            end else
                tilt <= 2'b00;

            if (hit_timer != 0) hit_timer <= hit_timer - 6'd1;

            if (rk_cross && !coll && !game_over && score != 5'd31)
                score <= score + 5'd1;

            if (coll) begin
                hit_timer <= 6'd60;
                if (lives <= 2'd1) begin
                    lives     <= 2'd0;
                    game_over <= 1'b1;
                end else
                    lives <= lives - 2'd1;
            end

            // restart: after the 1 s wait, press left or right
            if (game_over && hit_timer == 0 && (mv_l ^ mv_r)) begin
                game_over <= 1'b0;
                lives     <= 2'd3;
                score     <= 5'd0;
                hit_timer <= 6'd40;     // short grace period
                ship_off  <= 10'd0;
            end
        end
    end

    // ==================================================================
    //  HUD + final colour
    // ==================================================================
    wire hud_row = (vc[9:4] == 6'd1) && (vc[3:2] != 2'b11);          // rows 16..27
    wire life_on = hud_row && (hc[9:4] != 0) && (hc[9:4] <= {4'd0, lives}) && (hc[3:2] != 2'b11);
    wire bar     = (vc[9:2] == 8'd8) && (hc[9:4] != 0) && (hc[9:4] <= {1'b0, score});   // rows 32..35

    reg [5:0] color;
    always @* begin
        if (life_on)                 color = 6'b00_11_00;
        else if (bar && USE_SCORE != 0) color = 6'b11_11_00;
        else if (ship_on)            color = ship_col;
        else if (rock_on)            color = rock_col;
        else if (mstar)              color = mbright ? 6'b11_11_11 : 6'b10_10_10;
        else                         color = 6'b00_00_00;
    end

    // registered outputs
    reg       hs_r, vs_r;
    reg [5:0] rgb;
    always @(posedge clk) begin
        if (rst) begin
            hs_r <= 1'b1;
            vs_r <= 1'b1;
            rgb  <= 6'd0;
        end else begin
            hs_r <= hsync;
            vs_r <= vsync;
            rgb  <= visible ? color : 6'd0;
        end
    end

    // TinyVGA PMOD: {hsync, B0, G0, R0, vsync, B1, G1, R1}
    assign uo_out  = {hs_r, rgb[0], rgb[2], rgb[4], vs_r, rgb[1], rgb[3], rgb[5]};
    assign uio_out = 8'h00;
    assign uio_oe  = 8'h00;

    wire _unused = &{ena, uio_in, ui_in[7], ui_in[3:2], 1'b0};

endmodule
