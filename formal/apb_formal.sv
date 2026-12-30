// Formal wrapper for the APB register block and SRAM controller.
// Properties are written from docs/spec.md and use only ports and history registers kept here.
// The SRAM array is abstracted away by the script (its read data becomes a free input).
module apb_formal (
  input  logic        clk,
  input  logic        presetn,
  input  logic        psel,
  input  logic        penable,
  input  logic        pwrite,
  input  logic [7:0]  paddr,
  input  logic [31:0] pwdata
);
  logic [31:0] prdata, rdata, wdata;
  logic        pready, pslverr, start, wr, busy, done;
  logic [9:0]  addr;

  apb_regs u_regs (
    .pclk(clk), .presetn(presetn), .psel(psel), .penable(penable), .pwrite(pwrite),
    .paddr(paddr), .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
    .sram_start(start), .sram_wr(wr), .sram_addr(addr), .sram_wdata(wdata),
    .sram_busy(busy), .sram_done(done), .sram_rdata(rdata));

  sram_ctrl u_sram (
    .pclk(clk), .presetn(presetn), .start(start), .wr(wr), .addr(addr), .wdata(wdata),
    .busy(busy), .done(done), .rdata(rdata));

  wire       access = psel && penable;
  wire [5:0] widx   = paddr[7:2];
  wire       rd     = psel && !pwrite;

  // ---- Properties that must hold in every state, for every input (no history needed) ----
  always_comb begin
    assert (pready);
    assert (pslverr == (access && ((widx > 6'd5) || (pwrite && (widx == 6'd4 || widx == 6'd5)))));
    if (!rd) assert (prdata == 32'd0);
    if (rd && pslverr) assert (prdata == 32'd0);
    if (rd && widx > 6'd5) assert (prdata == 32'd0);
    if (rd && widx == 6'd5) assert (prdata == 32'hAB1E0001);
    if (rd && widx == 6'd0) assert (prdata[31:3] == 29'd0 && prdata[2] == wr && prdata[1] == 1'b0);
    if (rd && widx == 6'd1) assert (prdata[0] == busy && prdata[31:3] == 29'd0);
    if (rd && widx == 6'd2) assert (prdata == {22'd0, addr});
    if (rd && widx == 6'd3) assert (prdata == wdata);
    if (rd && widx == 6'd4) assert (prdata == rdata);
    assert (!(start && busy));
    assert (!done || busy);
  end

`ifdef TEMPORAL
  // ---- Properties over time (bounded model checking from reset) ----
  // ---- Shadow of the control bits, written from spec rules 1, 2, 4 and 8 ----
  wire ctrl_wr   = access && pwrite && (widx == 6'd0);
  wire status_wr = access && pwrite && (widx == 6'd1);
  wire start_req = ctrl_wr && pwdata[1];
  logic en_s, done_s, err_s;
  always_ff @(posedge clk or negedge presetn) begin
    if (!presetn) begin
      en_s <= 1'b0; done_s <= 1'b0; err_s <= 1'b0;
    end else begin
      if (ctrl_wr) en_s <= pwdata[0];
      if (done)                       done_s <= 1'b1;        // set wins over clear
      else if (status_wr && pwdata[1]) done_s <= 1'b0;
      if (start_req && (!en_s || busy)) err_s <= 1'b1;
      else if (status_wr && pwdata[2])  err_s <= 1'b0;
    end
  end
  always_comb begin
    // START is accepted exactly when EN was 1 before the write and the controller is idle
    assert (start == (start_req && en_s && !busy));
    if (rd && widx == 6'd0) assert (prdata[0] == en_s);
    if (rd && widx == 6'd1) assert (prdata[2:1] == {err_s, done_s});
  end
  logic h1, h2, h3, valid1, valid2, valid3, p_start, p_ok;
  logic [9:0]  p_addr;
  logic [31:0] p_wdata;
  logic        p_wr;
  always_ff @(posedge clk or negedge presetn) begin
    if (!presetn) begin
      h1 <= 1'b0; h2 <= 1'b0; h3 <= 1'b0;
      valid1 <= 1'b0; valid2 <= 1'b0; valid3 <= 1'b0;
      p_start <= 1'b0; p_ok <= 1'b0;
      p_addr <= 10'd0; p_wdata <= 32'd0; p_wr <= 1'b0;
    end else begin
      h1 <= busy; h2 <= h1; h3 <= h2;
      valid1 <= 1'b1; valid2 <= valid1; valid3 <= valid2;
      p_start <= start; p_ok <= 1'b1;
      p_addr <= addr; p_wdata <= wdata; p_wr <= wr;
    end
  end

  always_comb begin
    // spec 1/9: an accepted START makes BUSY go high in the next cycle
    if (presetn && p_ok && p_start) assert (busy);
    // spec 9: BUSY is high for exactly three cycles
    if (presetn && valid3) begin
      if (h1 && !h2 && !h3) assert (busy);     // was high one cycle: must still be high
      if (h1 && h2 && !h3)  assert (busy);     // was high two cycles: must still be high
      if (h1 && h2 && h3)   assert (!busy);    // was high three cycles: must be low now
    end
    // spec 3: ADDR, WDATA and WR do not change while BUSY stays high
    if (presetn && valid1 && h1 && busy) begin
      assert (addr == p_addr);
      assert (wdata == p_wdata);
      assert (wr == p_wr);
    end
  end
`endif
endmodule
