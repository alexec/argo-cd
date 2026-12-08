/-
Proofs of the contracts in Progsync.

go2lean made this file. `go2lean gen` adds a proof for each new
function; it does not change the proofs that are here.
-/
import Verify.Gen.Progsync

open Go2Lean Std.WP

namespace Verify.Progsync

theorem scaled.correct : scaled.spec := by
  intro isString valid percent intVal total
  go_verify [scaled]
go_spec scaled.correct

theorem maxUpdateAllowed.correct : maxUpdateAllowed.spec := by
  intro isString valid notZeroLiteral percent intVal total updateCount
  go_verify [maxUpdateAllowed]
go_spec maxUpdateAllowed.correct

theorem maxUpdateAllowedFixed.correct : maxUpdateAllowedFixed.spec := by
  intro isString valid notZeroLiteral percent intVal total updateCount
  go_verify [maxUpdateAllowedFixed]
go_spec maxUpdateAllowedFixed.correct

end Verify.Progsync
