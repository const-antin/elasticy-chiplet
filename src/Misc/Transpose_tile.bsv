package Transpose_tile;

import Types::*;
import Parameters::*;
import Vector::*;

// Transpose a TILE_SIZE x TILE_SIZE tile packed as Bit vector "Tile".
function Tile transpose_tile(Tile t);
	Vector#(TMul#(TILE_SIZE, TILE_SIZE), Scalar) flat = unpack(t);
	Vector#(TMul#(TILE_SIZE, TILE_SIZE), Scalar) out = replicate(0);

	Integer ts = valueOf(TILE_SIZE);
	for (Integer i = 0; i < ts; i = i + 1) begin
		for (Integer j = 0; j < ts; j = j + 1) begin
			Integer idx_in  = i * ts + j;
			Integer idx_out = j * ts + i;
			out[idx_out] = flat[idx_in];
		end
	end

	return pack(out);
endfunction


// Simple self-checking test bench
module mkTransposeTileTest(Empty);
	Integer ts = valueOf(TILE_SIZE);

	function Tile mkInputTile();
		Vector#(TMul#(TILE_SIZE, TILE_SIZE), Scalar) v = replicate(0);
		for (Integer i = 0; i < ts; i = i + 1) begin
			for (Integer j = 0; j < ts; j = j + 1) begin
				Integer idx = i * ts + j;
				v[idx] = fromInteger(idx);
			end
		end
		return pack(v);
	endfunction

	function Tile mkExpectedTranspose();
		Vector#(TMul#(TILE_SIZE, TILE_SIZE), Scalar) v = replicate(0);
		for (Integer i = 0; i < ts; i = i + 1) begin
			for (Integer j = 0; j < ts; j = j + 1) begin
				Integer idx_in  = i * ts + j;
				Integer idx_t   = j * ts + i;
				v[idx_t] = fromInteger(idx_in);
			end
		end
		return pack(v);
	endfunction

	rule run_once;
		let inT  = mkInputTile();
		let outT = transpose_tile(inT);
		let expT = mkExpectedTranspose();

		if (outT == expT) begin
			$display("[mkTransposeTileTest] PASS: transpose correct for TILE_SIZE=%0d", ts);
		end else begin
			$display("[mkTransposeTileTest] FAIL: transpose mismatch");
			$display("  in  = %0d bits", inT);
			$display("  out = %0d bits", outT);
			$display("  exp = %0d bits", expT);
		end

		$finish(0);
	endrule
endmodule

endpackage

