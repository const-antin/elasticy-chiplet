from abc import ABC, abstractmethod
from typing import Tuple, Union
from step_py.datatype import DynTile, Tile, MultiHot, Index, Uint64


class MapFn(ABC):
    """
    The parent class for functions that will be used in higher-order function operators
    such as Map.

    The apply function specifies the input type and the output type of the function.
    The functional behavior is identified through its name and additional arguments.
    """

    @abstractmethod
    def apply(self, input_tp: Tuple) -> Tile:
        pass

    def __str__(self) -> str:
        return self.__class__.__name__


class Matmul(MapFn):
    """
    A function that performs matrix multiplication.
    If `weight_transposed` is False, the tile shapes should be [M,K], [K,N]
    """

    # [Genghan] We need output dtype?
    weight_transposed: bool

    def __init__(self, weight_transposed: bool = False):
        super().__init__()
        self.weight_transposed = weight_transposed

    def apply(self, input_tp: Tuple) -> Tile:
        if len(input_tp) != 2:
            raise ValueError("Matmul requires exactly two input types.")

        # Assuming input_tp[0] and input_tp[1] are both Tile types
        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (isinstance(tile_a, Tile) and isinstance(tile_b, Tile)):
            raise TypeError("Both inputs to Matmul must be of type Tile.")

        if not self.weight_transposed:  # [M,K] x [K,N]
            if tile_a.shape[1] != tile_b.shape[0]:
                raise ValueError("Incompatible shapes for matrix multiplication.")

            # The resulting shape will be (tile_a.shape[:-1], tile_b.shape[1])
            result_shape = (
                tile_a.shape[0],
                tile_b.shape[1],
            )
        else:  # [M,K] x [N,K]
            if tile_a.shape[1] != tile_b.shape[1]:
                raise ValueError("Incompatible shapes for matrix multiplication.")

            # The resulting shape will be (tile_a.shape[:-1], tile_b.shape[-1])
            result_shape = (
                tile_a.shape[0],
                tile_b.shape[0],
            )

        return Tile(
            tile_dtype=tile_a.tile_dtype, shape=result_shape
        )  # Return the resulting Tile type


class DynMatmul(MapFn):
    """
    A function that performs matrix multiplication.
    If `weight_transposed` is False, the tile shapes should be [M,K], [K,N]
    """

    # [Genghan] We need output dtype?
    weight_transposed: bool

    def __init__(self, weight_transposed: bool = False):
        super().__init__()
        self.weight_transposed = weight_transposed

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 2:
            raise ValueError("Matmul requires exactly two input types.")

        # Assuming input_tp[0] and input_tp[1] are both Tile types
        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (
            isinstance(tile_a, (Tile, DynTile)) and isinstance(tile_b, (Tile, DynTile))
        ):
            raise TypeError("Both inputs to Matmul must be of type Tile.")

        if not self.weight_transposed:  # [M,K] x [K,N]
            if tile_a.shape[1] != tile_b.shape[0]:
                raise ValueError("Incompatible shapes for matrix multiplication.")

            # The resulting shape will be (tile_a.shape[:-1], tile_b.shape[1])
            result_shape = (
                tile_a.shape[0],
                tile_b.shape[1],
            )
        else:  # [M,K] x [N,K]
            if tile_a.shape[1] != tile_b.shape[1]:
                raise ValueError("Incompatible shapes for matrix multiplication.")

            # The resulting shape will be (tile_a.shape[:-1], tile_b.shape[-1])
            result_shape = (
                tile_a.shape[0],
                tile_b.shape[0],
            )

        if isinstance(result_shape[0], int) and isinstance(result_shape[1], int):
            return Tile(
                tile_dtype=tile_a.tile_dtype, shape=result_shape
            )  # Return the resulting Tile type
        else:
            return DynTile(
                tile_dtype=tile_a.tile_dtype, shape=result_shape
            )  # Return the resulting DynTile type


class Mul(MapFn):
    """
    A function that performs element-wise multiplication.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 2:
            raise ValueError("Mul requires exactly two input types.")

        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (
            isinstance(tile_a, (Tile, DynTile)) and isinstance(tile_b, (Tile, DynTile))
        ):
            raise TypeError("Both inputs to Mul must be of type Tile.")

        # Check if the shapes are broadcastable for element-wise multiplication
        tile_a_0, tile_a_1 = tile_a.shape
        tile_b_0, tile_b_1 = tile_b.shape

        # Check broadcastability for dimension 0
        if not ((tile_a_0 == tile_b_0) or (tile_a_0 == 1) or (tile_b_0 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )

        # Check broadcastability for dimension 1
        if not ((tile_a_1 == tile_b_1) or (tile_a_1 == 1) or (tile_b_1 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )

        # Calculate the output shape according to broadcast rules
        output_shape = ()
        if tile_a_0 == tile_b_0 and tile_a_1 == tile_b_1:
            output_shape = tile_a.shape
        else:
            output_shape = (max(tile_a_0, tile_b_0), max(tile_a_1, tile_b_1))

        if isinstance(output_shape[0], int) and isinstance(output_shape[1], int):
            return Tile(tile_dtype=tile_a.tile_dtype, shape=output_shape)
        else:
            return DynTile(tile_dtype=tile_a.tile_dtype, shape=output_shape)


class Sub(MapFn):
    """
    A function that performs element-wise subtraction (broadcastable),
    mirroring `Mul`'s exact broadcast-checking shape.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 2:
            raise ValueError("Sub requires exactly two input types.")

        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (
            isinstance(tile_a, (Tile, DynTile)) and isinstance(tile_b, (Tile, DynTile))
        ):
            raise TypeError("Both inputs to Sub must be of type Tile.")

        tile_a_0, tile_a_1 = tile_a.shape
        tile_b_0, tile_b_1 = tile_b.shape

        if not ((tile_a_0 == tile_b_0) or (tile_a_0 == 1) or (tile_b_0 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )
        if not ((tile_a_1 == tile_b_1) or (tile_a_1 == 1) or (tile_b_1 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )

        output_shape = ()
        if tile_a_0 == tile_b_0 and tile_a_1 == tile_b_1:
            output_shape = tile_a.shape
        else:
            output_shape = (max(tile_a_0, tile_b_0), max(tile_a_1, tile_b_1))

        if isinstance(output_shape[0], int) and isinstance(output_shape[1], int):
            return Tile(tile_dtype=tile_a.tile_dtype, shape=output_shape)
        else:
            return DynTile(tile_dtype=tile_a.tile_dtype, shape=output_shape)


class Max(MapFn):
    """
    A function that performs element-wise (binary, two-tensor) maximum,
    mirroring `Mul`'s exact broadcast-checking shape. Distinct from
    `RowWiseMax`, which is a tile-INTERNAL reduction, not a pairwise
    combine of two separate streamed operands.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 2:
            raise ValueError("Max requires exactly two input types.")

        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (
            isinstance(tile_a, (Tile, DynTile)) and isinstance(tile_b, (Tile, DynTile))
        ):
            raise TypeError("Both inputs to Max must be of type Tile.")

        tile_a_0, tile_a_1 = tile_a.shape
        tile_b_0, tile_b_1 = tile_b.shape

        if not ((tile_a_0 == tile_b_0) or (tile_a_0 == 1) or (tile_b_0 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )
        if not ((tile_a_1 == tile_b_1) or (tile_a_1 == 1) or (tile_b_1 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )

        output_shape = ()
        if tile_a_0 == tile_b_0 and tile_a_1 == tile_b_1:
            output_shape = tile_a.shape
        else:
            output_shape = (max(tile_a_0, tile_b_0), max(tile_a_1, tile_b_1))

        if isinstance(output_shape[0], int) and isinstance(output_shape[1], int):
            return Tile(tile_dtype=tile_a.tile_dtype, shape=output_shape)
        else:
            return DynTile(tile_dtype=tile_a.tile_dtype, shape=output_shape)


class MulImmediate(MapFn):
    """
    A function that performs element-wise multiplication.
    """

    constant: Union[int, float]

    def __init__(self, constant: Union[int, float]):
        super().__init__()
        self.constant = constant

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("Mul requires exactly two input types.")

        tile_a = input_tp[0]

        if not (isinstance(tile_a, (Tile, DynTile))):
            raise TypeError(f"The input to {str(self)} must be of type Tile.")

        return Tile(tile_dtype=tile_a.tile_dtype, shape=tile_a.shape)


class IsEqual(MapFn):
    """
    A function that performs element-wise equality comparison.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> MultiHot:
        if len(input_tp) != 2:
            raise ValueError("Is_equal requires exactly two input types.")

        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (isinstance(tile_a, Tile) and isinstance(tile_b, Tile)):
            raise TypeError("Both inputs to Is_equal must be of type Tile.")

        return MultiHot(2)  # This is basically a bool (0|1)


class Leq(MapFn):
    """
    Element-wise `<=`: 1.0 where the predicate holds, else 0.0.

    The mask primitive for causal and ragged-padding attention (GH #3). A mask
    is `Leq` over index streams; everything else the mask chain needs (`Mul`,
    `SubImmediate`, `MulImmediate`, `Add`) already exists, so this is the only
    new op required.

    Operands are positions, not data -- e.g. a key-column index against a
    per-request length -- so the output is a 0/1 multiplier for the data path
    rather than a value in it.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Tile:
        if len(input_tp) != 2:
            raise ValueError("Leq requires exactly two input types.")

        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (isinstance(tile_a, (Tile, DynTile)) and isinstance(tile_b, (Tile, DynTile))):
            raise TypeError("Both inputs to Leq must be of type Tile | DynTile.")

        # Shape follows the first operand: the mask is applied element-wise to
        # the stream being masked.
        return Tile(tile_dtype=tile_a.tile_dtype, shape=tile_a.shape)


class Add(MapFn):
    """
    A function that performs element-wise addition.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Tile:
        if len(input_tp) != 2:
            raise ValueError("All requires exactly two input types.")

        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (isinstance(tile_a, Tile) and isinstance(tile_b, Tile)):
            raise TypeError("Both inputs to Add must be of type Tile.")

        # Check if the shapes are broadcastable for element-wise multiplication
        tile_a_0, tile_a_1 = tile_a.shape
        tile_b_0, tile_b_1 = tile_b.shape

        # Check broadcastability for dimension 0
        if not ((tile_a_0 == tile_b_0) or (tile_a_0 == 1) or (tile_b_0 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )

        # Check broadcastability for dimension 1
        if not ((tile_a_1 == tile_b_1) or (tile_a_1 == 1) or (tile_b_1 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )

        # Calculate the output shape according to broadcast rules
        output_shape = (max(tile_a_0, tile_b_0), max(tile_a_1, tile_b_1))

        return Tile(tile_dtype=tile_a.tile_dtype, shape=output_shape)


class AddImmediate(MapFn):
    """
    A function that performs element-wise addition.
    """

    constant: Union[int, float]

    def __init__(self, constant: Union[int, float]):
        super().__init__()
        self.constant = constant

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("Add requires exactly one input type.")

        tile_a = input_tp[0]

        if not (isinstance(tile_a, (Tile, DynTile))):
            raise TypeError(f"The input to {str(self)} must be of type Tile.")

        return Tile(tile_dtype=tile_a.tile_dtype, shape=tile_a.shape)


class SubImmediate(MapFn):
    """
    A function that performs element-wise subtraction.
    """

    constant: Union[int, float]

    def __init__(self, constant: Union[int, float]):
        super().__init__()
        self.constant = constant

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("SubImmediate requires exactly one input type.")

        tile_a = input_tp[0]

        if not (isinstance(tile_a, (Tile, DynTile))):
            raise TypeError(f"The input to {str(self)} must be of type Tile.")

        return Tile(tile_dtype=tile_a.tile_dtype, shape=tile_a.shape)


class Div(MapFn):
    """
    A function that performs element-wise division.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Tile:
        if len(input_tp) != 2:
            raise ValueError("All requires exactly two input types.")

        tile_a, tile_b = input_tp[0], input_tp[1]

        if not (isinstance(tile_a, Tile) and isinstance(tile_b, Tile)):
            raise TypeError("Both inputs to Div must be of type Tile.")

        # Check if the shapes are broadcastable for element-wise multiplication
        tile_a_0, tile_a_1 = tile_a.shape
        tile_b_0, tile_b_1 = tile_b.shape

        # Check broadcastability for dimension 0
        if not ((tile_a_0 == tile_b_0) or (tile_a_0 == 1) or (tile_b_0 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )

        # Check broadcastability for dimension 1
        if not ((tile_a_1 == tile_b_1) or (tile_a_1 == 1) or (tile_b_1 == 1)):
            raise ValueError(
                f"Shapes are not broadcastable: {tile_a.shape} and {tile_b.shape}"
            )

        # Calculate the output shape according to broadcast rules
        output_shape = (max(tile_a_0, tile_b_0), max(tile_a_1, tile_b_1))

        return Tile(tile_dtype=tile_a.tile_dtype, shape=output_shape)


class Silu(MapFn):
    """
    A function that applies the SiLU activation function.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("SiLU requires exactly one input type.")

        in_tile = input_tp[0]

        if isinstance(in_tile, Tile):
            return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        elif isinstance(in_tile, DynTile):
            return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        else:
            raise TypeError("Input to SiLU must be of type Tile.")


class RowWiseSum(MapFn):
    """
    A function that performs reduction (add) between columns within a tile.
    This is used to do a row-wise reduction.
    It uses the initial value as the first accumulator.
    """

    def __init__(self, broadcast: bool = False):
        super().__init__()
        self.broadcast = broadcast

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("RowWiseReduction requires exactly one input type.")

        in_tile = input_tp[0]

        if not self.broadcast:
            if isinstance(in_tile, Tile):
                return Tile(tile_dtype=in_tile.tile_dtype, shape=(in_tile.shape[0], 1))
            elif isinstance(in_tile, DynTile):
                return DynTile(
                    tile_dtype=in_tile.tile_dtype, shape=(in_tile.shape[0], 1)
                )
            else:
                raise TypeError(
                    "Input to RowWiseReduction must be of type Tile | DynTile."
                )
        else:
            if isinstance(in_tile, Tile):
                return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
            elif isinstance(in_tile, DynTile):
                return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
            else:
                raise TypeError(
                    "Input to RowWiseReduction must be of type Tile | DynTile."
                )


class RowWiseMax(MapFn):
    """
    A function that performs reduction (max) between columns within a tile.
    This is used to do a row-wise reduction -- e.g. online-softmax's
    `m_ij = rowmax(S_ij)` over a `[Br, Bc]` score block.
    """

    def __init__(self, broadcast: bool = False):
        super().__init__()
        self.broadcast = broadcast

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("RowWiseReduction requires exactly one input type.")

        in_tile = input_tp[0]

        if not self.broadcast:
            if isinstance(in_tile, Tile):
                return Tile(tile_dtype=in_tile.tile_dtype, shape=(in_tile.shape[0], 1))
            elif isinstance(in_tile, DynTile):
                return DynTile(
                    tile_dtype=in_tile.tile_dtype, shape=(in_tile.shape[0], 1)
                )
            else:
                raise TypeError(
                    "Input to RowWiseReduction must be of type Tile | DynTile."
                )
        else:
            if isinstance(in_tile, Tile):
                return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
            elif isinstance(in_tile, DynTile):
                return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
            else:
                raise TypeError(
                    "Input to RowWiseReduction must be of type Tile | DynTile."
                )


class Exp(MapFn):
    """
    A function that applies the exponential function.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("Exp requires exactly one input type.")

        in_tile = input_tp[0]

        if isinstance(in_tile, Tile):
            return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        elif isinstance(in_tile, DynTile):
            return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        else:
            raise TypeError("Input to Exp must be of type Tile.")


class Pow2(MapFn):
    """
    A function that applies the power-of-2 function (2^x).
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("Pow2 requires exactly one input type.")

        in_tile = input_tp[0]

        if isinstance(in_tile, Tile):
            return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        elif isinstance(in_tile, DynTile):
            return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        else:
            raise TypeError("Input to Pow2 must be of type Tile.")


class Rsqrt(MapFn):
    """
    A function that applies the reciprocal square root function (1/sqrt(x)).
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("Rsqrt requires exactly one input type.")

        in_tile = input_tp[0]

        if isinstance(in_tile, Tile):
            return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        elif isinstance(in_tile, DynTile):
            return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        else:
            raise TypeError("Input to Rsqrt must be of type Tile.")


class MaskRow(MapFn):
    """
    A function that applies a mask to the input tile.

    func signature: int -> Tile
    """

    tile: Tile

    def __init__(self, tile: Tile):
        super().__init__()
        self.tile = tile

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("MaskRow requires exactly one input type.")

        if isinstance(self.tile, Tile):
            return Tile(tile_dtype=self.tile.tile_dtype, shape=(self.tile.shape[0], 1))
        else:
            raise TypeError("Input to MaskRow must be of type Tile | DynTile.")


class MaskCol(MapFn):
    """
    Column-oriented sibling of `MaskRow`: a valid-element count in, a
    [1, cols] mask tile out (1.0 for the first `count` columns, 0.0 after).

    This is the ragged-padding mask primitive (GH #3). `MaskRow` yields a
    [rows, 1] *row* selector, but padding runs along the KV axis, which is
    dimension 1 of a `qkt` score tile [query_per_kvhead, tileN] -- so the mask
    must be a row of per-column values, not a column of per-row ones.

    SEMANTICS, load-bearing: a count of `n` yields 1.0 in columns `[0, n)` and
    0.0 from `n` on, and a count `>= cols` yields an ALL-ONES tile. The clamp is
    what lets a caller skip an explicit "is this the ragged tile?" select: feed
    a count that is exactly the valid width on the ragged tile and anything
    larger elsewhere, and both cases fall out. `flashattn.py` relies on this.

    func signature: int -> Tile
    """

    tile: Tile

    def __init__(self, tile: Tile):
        super().__init__()
        self.tile = tile

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 1:
            raise ValueError("MaskCol requires exactly one input type.")

        if isinstance(self.tile, Tile):
            return Tile(tile_dtype=self.tile.tile_dtype, shape=(1, self.tile.shape[1]))
        else:
            raise TypeError("Input to MaskCol must be of type Tile | DynTile.")


class SetOffset(MapFn):
    """
    A function that sets the offset of a specific tile.
    - lhs: Tile
    - rhs: Offset ([1,1] tile)
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 2:
            raise ValueError("SetOffset requires exactly two input types.")

        in_tile, offset = input_tp[0], input_tp[1]

        if isinstance(in_tile, Tile):
            return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        elif isinstance(in_tile, DynTile):
            return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        else:
            raise TypeError("Input to SetOffset must be of type Tile | DynTile.")


class RowWiseAppend(MapFn):
    """
    A function that appends a row to a tile.
    This does not change the shape of the tile, but increments the offset by 1 and
    writes the row in the new position.
    - lhs: Tile (N,D)
    - rhs: Tile to append (1,D)
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 2:
            raise ValueError("RowWiseAppend requires exactly two input types.")

        in_tile, new_row = input_tp[0], input_tp[1]

        if isinstance(in_tile, Tile):
            return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        elif isinstance(in_tile, DynTile):
            return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        else:
            raise TypeError("Input to SetOffset must be of type Tile | DynTile.")


class ColWiseAppend(MapFn):
    """
    A function that appends a column to a tile.
    This does not change the shape of the tile, but increments the offset by 1 and
    writes the column in the new position.
    - lhs: Tile (D,N)
    - rhs: Tile to append (1,D) - the natural row-major per-item shape (same
      convention as RowWiseAppend's rhs); it is transposed internally into a
      (D,1) column before being spliced in, so callers don't need a separate
      transpose in the STeP graph.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Union[Tile, DynTile]:
        if len(input_tp) != 2:
            raise ValueError("ColWiseAppend requires exactly two input types.")

        in_tile, new_col = input_tp[0], input_tp[1]

        if isinstance(in_tile, Tile):
            return Tile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        elif isinstance(in_tile, DynTile):
            return DynTile(tile_dtype=in_tile.tile_dtype, shape=in_tile.shape)
        else:
            raise TypeError("Input to SetOffset must be of type Tile | DynTile.")


class CacheWriteAddrGen(MapFn):
    """
    A function that generates the address for the cache write.
    Can be decomposed into a Map doing a MAC operation

    """

    row_offset: int

    def __init__(self, row_offset: int):
        super().__init__()
        self.row_offset = row_offset

    def apply(self, input_tp: Tuple) -> Tile:
        if len(input_tp) != 2:
            raise ValueError("CacheWriteAddrGen requires exactly two input types.")

        in_tile, seq_len = input_tp[0], input_tp[1]

        assert (
            isinstance(in_tile, Tile)
            and in_tile.shape == (1, 1)
            and in_tile.tile_dtype == Uint64()
        )
        assert (
            isinstance(seq_len, Tile)
            and seq_len.shape == (1, 1)
            and seq_len.tile_dtype == Uint64()
        )

        return Tile(tile_dtype=Uint64(), shape=(1, 1))


class SelectToScalar(MapFn):
    """
    A function that converts a MultiHot datatype to a scalar Uint64 value.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Tile:
        if len(input_tp) != 1:
            raise ValueError("SelectToScalar requires exactly one input type.")

        multihot = input_tp[0]

        if not isinstance(multihot, MultiHot):
            raise TypeError("Input to SelectToScalar must be of type MultiHot.")

        return Tile(tile_dtype=Uint64(), shape=(1, 1))


class MultihotToU64(MapFn):
    """
    A function that converts a MultiHot datatype to a Uint64 tile containing the selected indices.
    """

    def __init__(self):
        super().__init__()

    def apply(self, input_tp: Tuple) -> Tile:
        if len(input_tp) != 1:
            raise ValueError("MultihotToU64 requires exactly one input type.")

        multihot = input_tp[0]

        if not isinstance(multihot, MultiHot):
            raise TypeError("Input to MultihotToU64 must be of type MultiHot.")

        return Tile(tile_dtype=Uint64(), shape=(1, multihot.total_n))


class U64ToMultihot(MapFn):
    """
    A function that converts a Uint64 tile to a MultiHot datatype.
    Inverse of MultihotToU64.
    """

    width: int

    def __init__(self, width: int):
        super().__init__()
        self.width = width

    def apply(self, input_tp: Tuple) -> MultiHot:
        if len(input_tp) != 1:
            raise ValueError("U64ToMultihot requires exactly one input type.")

        tile = input_tp[0]

        if not isinstance(tile, Tile):
            raise TypeError("Input to U64ToMultihot must be of type Tile.")

        return MultiHot(self.width)


class ToConstInt(MapFn):
    """
    A function that converts a MultiHot datatype to a constant scalar Uint64 value.
    """

    constant: int

    def __init__(self, constant: int):
        super().__init__()
        self.constant = constant

    def apply(self, input_tp: Tuple) -> Tile:
        if len(input_tp) != 1:
            raise ValueError("ToConstInt requires exactly one input type.")

        return Tile(tile_dtype=Uint64(), shape=(1, 1))
