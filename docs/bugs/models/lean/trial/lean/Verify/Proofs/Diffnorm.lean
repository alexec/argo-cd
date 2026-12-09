/-
Proofs of the contracts in Diffnorm.

go2lean made this file. `go2lean gen` adds a proof for each new
function; it does not change the proofs that are here.
-/
import Verify.Gen.Diffnorm

open Go2Lean Std.WP

namespace Verify.Diffnorm

theorem removeNamespaceAnnotation.correct : removeNamespaceAnnotation.spec := by
  intro m
  go_verify [removeNamespaceAnnotation]
go_spec removeNamespaceAnnotation.correct

end Verify.Diffnorm
