//=============================================================================
// clock_gate — latch-based integrated clock gate
//
// Synthesis instantiates the sky130 ICG directly: Yosys does not infer clock
// gates, and the cell's .lib carries the clock-gating setup/hold checks on
// GATE. test_en is the scan enable (SCE): it forces the clock on during
// test. Tie it to 0 when there is no DFT.
//
// Simulation uses the equivalent behavior: a latch that is transparent
// while clk is low, so en only takes effect at the next rising edge and
// gclk never glitches.
//=============================================================================
module clock_gate (
	input	logic	clk,
	input	logic	en,
	input	logic	test_en,
	output	logic	gclk
);

`ifdef SYNTHESIS
sky130_fd_sc_hd__sdlclkp_1 icg_cell (
	.CLK(clk),
	.GATE(en),
	.SCE(test_en),
	.GCLK(gclk)
);
`else
logic	en_latch;

always_latch begin
	if(!clk)	en_latch <= en | test_en;
end

assign gclk = clk & en_latch;
`endif

endmodule
