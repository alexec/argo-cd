/-
Proofs of the contracts in Appname.

go2lean made this file. `go2lean gen` adds a proof for each new
function; it does not change the proofs that are here.
-/
import Verify.Gen.Appname

open Go2Lean Std.WP

namespace Verify.Appname

theorem parseName.correct : parseName.spec := by
  intro qualifiedName defaultNs delim
  go_verify [parseName]
go_spec parseName.correct

theorem ParseFromQualifiedName.correct : ParseFromQualifiedName.spec := by
  intro qualifiedAppName defaultNs
  go_verify [ParseFromQualifiedName]
go_spec ParseFromQualifiedName.correct

theorem ParseInstanceName.correct : ParseInstanceName.spec := by
  intro appName defaultNs
  go_verify [ParseInstanceName]
go_spec ParseInstanceName.correct

theorem AppInstanceName.correct : AppInstanceName.spec := by
  intro appName appNs defaultNs
  go_verify [AppInstanceName]
go_spec AppInstanceName.correct

end Verify.Appname
