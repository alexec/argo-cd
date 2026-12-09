/-
Proofs of the contracts in Helmvalues.

go2lean made this file. `go2lean gen` adds a proof for each new
function; it does not change the proofs that are here.
-/
import Verify.Gen.Helmvalues

open Go2Lean Std.WP

namespace Verify.Helmvalues

theorem ApplicationSource.GetAPIVersionsOrDefault.correct : ApplicationSource.GetAPIVersionsOrDefault.spec := by
  intro source defaultAPIVersions
  go_verify [ApplicationSource.GetAPIVersionsOrDefault]
go_spec ApplicationSource.GetAPIVersionsOrDefault.correct

end Verify.Helmvalues
