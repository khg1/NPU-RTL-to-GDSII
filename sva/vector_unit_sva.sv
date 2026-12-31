//=============================================================================
// vector_unit_sva — checks the RTL side of the vector_unit 2-cycle MCP
//
// set_multicycle_path 2 is only safe if the operand registers do not change
// between the launch edge and the capture edge. If this fires, the MCP in
// the SDC is hiding a real silicon failure.
//=============================================================================
module vector_unit_sva #(
	parameter int NUM_LANES = 16,
	parameter int ACC_WIDTH = 16
)(
	input	logic						clk, resetn,
	input	logic						en,
	input	logic						reg_valid_d1,
	input	logic	[NUM_LANES-1:0][ACC_WIDTH-1:0]		reg_a,
	input	logic	[NUM_LANES-1:0][ACC_WIDTH-1:0]		reg_b,
	input	logic	[ACC_WIDTH-1:0]				reg_scale,
	input	logic	[1:0]					reg_op,
	input	logic						result_valid
);

// On the capture edge the operands still hold what was launched one cycle
// earlier, i.e. they were not reloaded mid-path.
property p_mcp_operands_stable;
	@(posedge clk)	disable iff (!resetn)
	reg_valid_d1 |-> ($stable(reg_a) && $stable(reg_b) && $stable(reg_scale) && $stable(reg_op));
endproperty

// Written with $past rather than "en |-> ##3 result_valid" so Verilator
// (which does not support implication into a sequence) can run it too.
property p_valid_latency;
	@(posedge clk)	disable iff (!resetn)
	$past(en, 3) |-> result_valid;
endproperty

assert property(p_mcp_operands_stable) else	$error("vector_unit MCP violated: operands changed before capture");
assert property(p_valid_latency) else		$error("vector_unit latency mismatch");

endmodule

bind vector_unit vector_unit_sva #(
	.NUM_LANES(NUM_LANES),
	.ACC_WIDTH(ACC_WIDTH)
) mcp_sva_inst (.*);
