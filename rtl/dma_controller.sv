//=============================================================================
// dma_controller
//
//   aclk domain                 |   clk domain
//                               |
//   AXI4 ──► dma_axi_slave ──► async_fifo (cmd) ──► dma_engine ──► SRAM p0 (write)
//              ▲                |                     │   ▲
//              │ STATUS/RESULT  |                     │   └─── SRAM p1 (read)
//              └── done_toggle sync + capture ◄───────┴──► npu_core data_in/valid
//
// Clock crossings (all in this module):
//   aclk -> clk   command FIFO: gray pointers through 2-flop synchronizers;
//                 the dual_RAM array is written on aclk and read on clk
//   clk -> aclk   done_toggle (2-flop synchronizer) and npu_result
//                 (quasi-static bus, captured on the synchronized toggle edge)
//=============================================================================
module dma_controller
	import dma_pkg::*;
#(
	parameter int GRID_DIM = 2,
	parameter int ACC_WIDTH = 32,
	parameter int BEAT_WIDTH = 16,
	parameter int TOTAL_BEATS = 5,
	parameter int FIFO_AW = 3		// command FIFO depth = 2**FIFO_AW
)(
	input	logic						aclk, aresetn,
	input	logic						clk, resetn,

	// AXI4 slave (aclk)
	input	logic						s_axi_awvalid,
	output	logic						s_axi_awready,
	input	logic	[31:0]					s_axi_awaddr,
	input	logic	[7:0]					s_axi_awlen,
	input	logic	[2:0]					s_axi_awsize,
	input	logic	[1:0]					s_axi_awburst,
	input	logic						s_axi_wvalid,
	output	logic						s_axi_wready,
	input	logic	[31:0]					s_axi_wdata,
	input	logic	[3:0]					s_axi_wstrb,
	input	logic						s_axi_wlast,
	output	logic						s_axi_bvalid,
	input	logic						s_axi_bready,
	output	logic	[1:0]					s_axi_bresp,
	input	logic						s_axi_arvalid,
	output	logic						s_axi_arready,
	input	logic	[31:0]					s_axi_araddr,
	input	logic	[7:0]					s_axi_arlen,
	input	logic	[2:0]					s_axi_arsize,
	input	logic	[1:0]					s_axi_arburst,
	output	logic						s_axi_rvalid,
	input	logic						s_axi_rready,
	output	logic	[31:0]					s_axi_rdata,
	output	logic	[1:0]					s_axi_rresp,
	output	logic						s_axi_rlast,

	// SRAM (clk)
	output	logic						sram_csb0, sram_web0,
	output	logic	[3:0]					sram_wmask0,
	output	logic	[SRAM_AW-1:0]				sram_addr0,
	output	logic	[31:0]					sram_din0,
	output	logic						sram_csb1,
	output	logic	[SRAM_AW-1:0]				sram_addr1,
	input	logic	[31:0]					sram_dout1,

	// npu_core (clk)
	output	logic	signed	[BEAT_WIDTH-1:0]		npu_data_in,
	output	logic						npu_valid,
	input	logic						npu_ready,
	input	logic						npu_out_valid,
	output	logic	[1:0]					npu_vec_op_sel, npu_act_fn_sel,
	output	logic	signed	[ACC_WIDTH-1:0]			npu_vect_scale,
	input	logic	signed	[GRID_DIM-1:0][ACC_WIDTH-1:0]	npu_result,
	output	logic						job_active	// npu_core clock-gate enable
);

dma_cmd_t	cmd_wdata, cmd_rdata;
logic		cmd_wr_en, cmd_wfull;
logic		cmd_rd_en, cmd_rempty;
logic		done_toggle;

dma_axi_slave #(
	.GRID_DIM(GRID_DIM),
	.ACC_WIDTH(ACC_WIDTH)
) axi_slave_inst (.*);

async_fifo #(
	.DATA_WIDTH($bits(dma_cmd_t)),
	.ADDR_WIDTH(FIFO_AW)
) cmd_fifo_inst (
	.wclk(aclk),
	.wrst_n(aresetn),
	.wr_en(cmd_wr_en),
	.write_data(cmd_wdata),
	.wfull(cmd_wfull),
	.rclk(clk),
	.rrst_n(resetn),
	.rd_en(cmd_rd_en),
	.rdata(cmd_rdata),
	.rempty(cmd_rempty)
);

dma_engine #(
	.ACC_WIDTH(ACC_WIDTH),
	.BEAT_WIDTH(BEAT_WIDTH),
	.TOTAL_BEATS(TOTAL_BEATS)
) engine_inst (.*);

endmodule
