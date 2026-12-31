//=============================================================================
// npu_tile — physical-design top
//
// AXI4 master (e.g. the CPU_RISC core) on aclk  ──►  dma_controller
//   ──► sky130 OpenRAM weight/activation/bias buffer (sram_1rw1r_32_256_8)
//   ──► npu_core (2x2 systolic array) on npu_clk, a gated copy of clk
//
// aclk and clk are asynchronous to each other; every crossing is inside
// dma_controller. rst_n is asserted asynchronously and released per domain
// by its own reset_sync.
//
// npu_core's clock runs only while the DMA has a job in flight
// (job_active); between jobs its registers, including data_out, hold.
//
// Programming one job (all AXI writes, see dma_pkg for the address map):
//   1. Write the TOTAL_BEATS beats into the SRAM window at BASE, one beat
//      per 32-bit word (only the low BEAT_WIDTH bits are used):
//        GRID_DIM weight rows (row 0 first, lowest byte = column 0),
//        then one activation beat, then GRID_DIM bias words (Q8.8).
//   2. Write CFG, SCALE, BASE, then CTRL = 1.
//   3. Poll STATUS.done, then read RESULT[0 .. GRID_DIM-1].
//
// The SRAM is clocked by clk on both ports. Its behavioral model delays
// dout by 3 time units after the falling edge, so simulate with a clk
// period above 6 ns (1 ns timescale).
//=============================================================================
module npu_tile #(
	parameter int GRID_DIM = 2,
	parameter int WT_WIDTH = 8,
	parameter int ACT_WIDTH = 8,
	parameter int ACC_WIDTH = 32
)(
	input	logic		aclk,		// AXI / host clock
	input	logic		clk,		// core clock, asynchronous to aclk
	input	logic		rst_n,

	input	logic		s_axi_awvalid,
	output	logic		s_axi_awready,
	input	logic	[31:0]	s_axi_awaddr,
	input	logic	[7:0]	s_axi_awlen,
	input	logic	[2:0]	s_axi_awsize,
	input	logic	[1:0]	s_axi_awburst,
	input	logic		s_axi_wvalid,
	output	logic		s_axi_wready,
	input	logic	[31:0]	s_axi_wdata,
	input	logic	[3:0]	s_axi_wstrb,
	input	logic		s_axi_wlast,
	output	logic		s_axi_bvalid,
	input	logic		s_axi_bready,
	output	logic	[1:0]	s_axi_bresp,
	input	logic		s_axi_arvalid,
	output	logic		s_axi_arready,
	input	logic	[31:0]	s_axi_araddr,
	input	logic	[7:0]	s_axi_arlen,
	input	logic	[2:0]	s_axi_arsize,
	input	logic	[1:0]	s_axi_arburst,
	output	logic		s_axi_rvalid,
	input	logic		s_axi_rready,
	output	logic	[31:0]	s_axi_rdata,
	output	logic	[1:0]	s_axi_rresp,
	output	logic		s_axi_rlast
);

import dma_pkg::*;

// One weight row per beat; mirrors npu_core's beat accounting.
localparam int BEAT_WIDTH	= GRID_DIM * WT_WIDTH;
localparam int WT_BEATS		= GRID_DIM * (GRID_DIM / (BEAT_WIDTH / WT_WIDTH));
localparam int ACT_BEATS	= GRID_DIM / (BEAT_WIDTH / ACT_WIDTH);
localparam int BIAS_BEATS	= GRID_DIM;
localparam int TOTAL_BEATS	= WT_BEATS + ACT_BEATS + BIAS_BEATS;

if(BEAT_WIDTH > 32) begin : gen_beat_check
	$error("npu_tile: GRID_DIM * WT_WIDTH must fit in one 32-bit SRAM word");
end

logic					aresetn, resetn;
logic					job_active, npu_clk;

logic					sram_csb0, sram_web0, sram_csb1;
logic	[3:0]				sram_wmask0;
logic	[SRAM_AW-1:0]			sram_addr0, sram_addr1;
logic	[31:0]				sram_din0, sram_dout1;

logic	signed	[BEAT_WIDTH-1:0]	npu_data_in;
logic					npu_valid, npu_ready, npu_out_valid;
logic	[1:0]				npu_vec_op_sel, npu_act_fn_sel;
logic	signed	[ACC_WIDTH-1:0]		npu_vect_scale;
logic	signed	[GRID_DIM-1:0][ACC_WIDTH-1:0]	npu_result;

//===================== resets =====================
reset_sync aclk_rst_inst (.clk(aclk), .rst_n_async(rst_n), .rst_n_sync(aresetn));
reset_sync clk_rst_inst  (.clk(clk),  .rst_n_async(rst_n), .rst_n_sync(resetn));

//===================== DMA controller =====================
dma_controller #(
	.GRID_DIM(GRID_DIM),
	.ACC_WIDTH(ACC_WIDTH),
	.BEAT_WIDTH(BEAT_WIDTH),
	.TOTAL_BEATS(TOTAL_BEATS)
) dma_inst (.*);

//===================== SRAM macro (hard macro, blackbox in synthesis) =====================
sram_1rw1r_32_256_8_sky130 sram_inst (
	.clk0(clk),
	.csb0(sram_csb0),
	.web0(sram_web0),
	.wmask0(sram_wmask0),
	.addr0(sram_addr0),
	.din0(sram_din0),
	.dout0(),
	.clk1(clk),
	.csb1(sram_csb1),
	.addr1(sram_addr1),
	.dout1(sram_dout1)
);

//===================== compute =====================
clock_gate npu_cg_inst (
	.clk(clk),
	.en(job_active),
	.test_en(1'b0),
	.gclk(npu_clk)
);

npu_core #(
	.DATA_WIDTH(BEAT_WIDTH),
	.GRID_DIM(GRID_DIM),
	.WT_WIDTH(WT_WIDTH),
	.ACT_WIDTH(ACT_WIDTH),
	.ACC_WIDTH(ACC_WIDTH)
) npu_core_inst (
	.clk(npu_clk),
	.resetn(resetn),
	.data_in(npu_data_in),
	.vec_op_sel(npu_vec_op_sel),
	.act_fn_sel(npu_act_fn_sel),
	.valid(npu_valid),
	.vect_scale(npu_vect_scale),
	.data_out(npu_result),
	.out_valid(npu_out_valid),
	.ready(npu_ready)
);

endmodule
