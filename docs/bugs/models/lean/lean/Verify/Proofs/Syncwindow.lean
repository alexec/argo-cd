/-
Proofs of the contracts in Syncwindow.
-/
import Verify.Gen.Syncwindow

open Go2Lean Std.WP

namespace Verify.Syncwindow

theorem hasDeny.correct : hasDeny.spec := by
  intro w
  vcgen [hasDeny]
  all_goals go_auto
  all_goals (go_norm; try grind)
  case vc8 =>
    have hnd : w.data[i.toInt.toNat]!.Deny = false := ‹_›
    have hlt : i.toInt < ↑w.data.size := ‹_›
    obtain ⟨hmb, ⟨h0, hle⟩, hd, hm⟩ := ‹(↑w.data.size - i.toInt).toNat = _ ∧ _›
    -- Element i is not a deny window, so j < i+1 and j < i select the same deny windows.
    have key : ∀ j : Int, ((0 ≤ j ∧ j < i.toInt + 1) ∧ w.data[j.toNat]!.Deny = true) ↔
        ((0 ≤ j ∧ j < i.toInt) ∧ w.data[j.toNat]!.Deny = true) := by
      intro j
      constructor
      · rintro ⟨⟨hj0, hj1⟩, hjd⟩
        refine ⟨⟨hj0, ?_⟩, hjd⟩
        rcases Int.lt_or_eq_of_le (Int.lt_add_one_iff.mp hj1) with h | h
        · exact h
        · subst h; simp_all
      · rintro ⟨⟨hj0, hj1⟩, hjd⟩
        exact ⟨⟨hj0, by omega⟩, hjd⟩
    refine ⟨?_, ⟨by omega, by omega⟩, ?_, ?_⟩
    · subst hmb; have : (0:Int) ≤ ↑w.data.size - (i.toInt + 1) := by omega
      exact (Int.toNat_lt_toNat (by omega)).mpr (by omega)
    · rw [hd]; constructor
      · rintro ⟨j, hj⟩; exact ⟨j, (key j).mpr hj⟩
      · rintro ⟨j, hj⟩; exact ⟨j, (key j).mp hj⟩
    · rw [hm]; constructor
      · rintro ⟨h1, h2⟩; exact ⟨h1, fun j hj => h2 j ((key j).mp hj)⟩
      · rintro ⟨h1, h2⟩; exact ⟨h1, fun j hj => h2 j ((key j).mpr hj)⟩
go_spec hasDeny.correct

end Verify.Syncwindow
