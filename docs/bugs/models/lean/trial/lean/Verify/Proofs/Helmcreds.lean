/-
Proofs of the contracts in Helmcreds.

go2lean made this file. `go2lean gen` adds a proof for each new
function; it does not change the proofs that are here.
-/
import Verify.Gen.Helmcreds

open Go2Lean Std.WP

namespace Verify.Helmcreds

theorem getRepoCredential.correct : getRepoCredential.spec := by
  intro repoCredentials repoURL
  go_verify [getRepoCredential]
go_spec getRepoCredential.correct

end Verify.Helmcreds
