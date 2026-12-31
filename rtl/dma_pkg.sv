//=============================================================================
// dma_pkg — DMA controller address map and command format
//
// AXI byte address map (32-bit words):
//   addr[12] == 0  SRAM window, word address = addr[9:2]   (write-only)
//   addr[12] == 1  CSRs, index = addr[6:2]:
//     0x1000  CTRL    W   [0] start (write 1)
//     0x1004  CFG     RW  [1:0] vec_op_sel, [3:2] act_fn_sel
//     0x1008  SCALE   RW  vect_scale
//     0x100C  BASE    RW  [7:0] SRAM word address of the job's first beat
//     0x1010  STATUS  R   [0] busy, [1] done
//     0x1020  RESULT  R   lane i at 0x1020 + 4*i
//=============================================================================
package dma_pkg;

localparam int		SRAM_AW		= 8;	// 256 words

localparam logic [4:0]	CSR_CTRL	= 5'h00;
localparam logic [4:0]	CSR_CFG		= 5'h01;
localparam logic [4:0]	CSR_SCALE	= 5'h02;
localparam logic [4:0]	CSR_BASE	= 5'h03;
localparam logic [4:0]	CSR_STATUS	= 5'h04;
localparam logic [4:0]	CSR_RESULT	= 5'h08;

// One AXI write beat, carried across the aclk -> clk async FIFO
typedef struct packed {
	logic			is_csr;
	logic	[SRAM_AW-1:0]	addr;	// SRAM word address, or CSR index
	logic	[3:0]		strb;
	logic	[31:0]		data;
} dma_cmd_t;

endpackage
