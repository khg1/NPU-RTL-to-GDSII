//=============================================================================
// reset_sync
//
// Asynchronous assert, synchronous deassert. One instance per clock domain so
// each domain leaves reset on its own clock edge (recovery/removal-safe).
//=============================================================================
module reset_sync (
	input	logic	clk,
	input	logic	rst_n_async,
	output	logic	rst_n_sync
);

logic	[1:0]	sync;

always_ff @(posedge clk or negedge rst_n_async) begin
	if(!rst_n_async)	sync <= '0;
	else			sync <= {sync[0], 1'b1};
end

assign rst_n_sync = sync[1];

endmodule
