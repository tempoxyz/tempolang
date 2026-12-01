/-
  The node's hand-written TIP-20 glue (node/pc_tip20.tl) proved from source
  over tl0's wp semantics: validate_transfer's checks (Validate*.lean) and
  the word helpers np_t20_consume, transferFrom's allowance spend, runs
  (Bytes, Words, Arith; the spend itself is open).
-/
import Glue.Ast
import Glue.Src
import Glue.Bytes
import Glue.Words
import Glue.Arith
import Glue.ValidateSrc
import Glue.ValidateAst
import Glue.Validate
import Glue.ValidateProof
import Glue.ValidatePol
