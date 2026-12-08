/-
Proofs of the contracts in Sharding.

go2lean made this file. `go2lean gen` adds a proof for each new
function; it does not change the proofs that are here.
-/
import Verify.Gen.Sharding

open Go2Lean Std.WP

namespace Verify.Sharding

/-! Conversion lemmas for `int32(h % uint32(replicas))`, for the hand proof of `legacyShard`. -/
theorem conv_int64_uint32 (x : Int64) (h0 : 0 ≤ x.toInt) (h1 : x.toInt < 4294967296) :
    (conv x : UInt32).toNat = x.toInt.toNat := by
  show (UInt32.ofInt x.toInt).toNat = _
  simp only [UInt32.ofInt, UInt32.toNat_ofNat']
  rw [Int.emod_eq_of_lt h0 (by omega)]
  exact Nat.mod_eq_of_lt (by omega)

theorem conv_uint32_int32 (x : UInt32) (h : x.toNat < 2147483648) :
    (conv x : Int32).toInt = x.toNat := by
  show (Int32.ofInt (x.toNat : Int)).toInt = _
  rw [Int32.toInt_ofInt]
  exact Int.bmod_eq_of_le (by simp [Int32.size] <;> omega) (by simp [Int32.size] <;> omega)

theorem conv_int32_int64 (x : Int32) : (conv x : Int64).toInt = x.toInt := by
  show (Int64.ofInt x.toInt).toInt = _
  rw [Int64.toInt_ofInt]
  have := x.le_toInt
  have := x.toInt_lt
  exact Int.bmod_eq_of_le (by simp [Int64.size] <;> omega) (by simp [Int64.size] <;> omega)

theorem getDefaultShardMappingData.correct : getDefaultShardMappingData.spec := by
  intro replicas
  go_verify [getDefaultShardMappingData]
go_spec getDefaultShardMappingData.correct

theorem generateDefaultShardMappingCM.correct : generateDefaultShardMappingCM.spec := by
  intro replicas shard
  go_verify [generateDefaultShardMappingCM]
go_spec generateDefaultShardMappingCM.correct

theorem staticShard.correct : staticShard.spec := by
  intro replicasCount shardNumber inferred
  go_verify [staticShard]
go_spec staticShard.correct

theorem legacyShard.correct : legacyShard.spec := by
  intro replicas isNil hasShard shard emptyID hash
  vcgen [legacyShard]
  all_goals go_auto
  -- The hash path: replicas is from 1 to 2^31-1, so the conversions keep the value.
  case vc9 =>
    obtain ⟨⟨hr0, hr1⟩, _⟩ := ‹(0 < replicas.toInt ∧ replicas.toInt ≤ 2147483647) ∧ _›
    intro hc
    have h2 : (conv replicas : UInt32).toNat = 0 := by rw [hc]; rfl
    rw [conv_int64_uint32 _ (by omega) (by omega)] at h2
    omega
  case vc10 =>
    obtain ⟨⟨hr0, hr1⟩, _⟩ := ‹(0 < replicas.toInt ∧ replicas.toInt ≤ 2147483647) ∧ _›
    subst_vars
    have hm : (hash % (conv replicas : UInt32)).toNat < replicas.toInt.toNat := by
      rw [UInt32.toNat_mod, conv_int64_uint32 _ (by omega) (by omega)]
      exact Nat.mod_lt _ (by omega)
    rw [conv_int32_int64, conv_uint32_int32 _ (by omega)]
    omega
  case vc11 =>
    obtain ⟨⟨hr0, hr1⟩, _⟩ := ‹(0 < replicas.toInt ∧ replicas.toInt ≤ 2147483647) ∧ _›
    subst_vars
    have hm : (hash % (conv replicas : UInt32)).toNat < replicas.toInt.toNat := by
      rw [UInt32.toNat_mod, conv_int64_uint32 _ (by omega) (by omega)]
      exact Nat.mod_lt _ (by omega)
    rw [conv_int32_int64, conv_uint32_int32 _ (by omega)]
    omega
  -- vc5 stays: a negative manual shard. See docs/bugs/negative-cluster-shard-is-managed-by-no-controller.md.
go_spec legacyShard.correct

theorem roundRobinShard.correct : roundRobinShard.spec := by
  intro replicas hasShard shard clusterIndex
  go_verify [roundRobinShard]
go_spec roundRobinShard.correct

theorem generateDefaultShardMappingCMFixed.correct : generateDefaultShardMappingCMFixed.spec := by
  intro replicas shard
  go_verify [generateDefaultShardMappingCMFixed]
go_spec generateDefaultShardMappingCMFixed.correct

theorem staticShardFixed.correct : staticShardFixed.spec := by
  intro replicasCount shardNumber inferred
  go_verify [staticShardFixed]
go_spec staticShardFixed.correct

theorem legacyShardFixed.correct : legacyShardFixed.spec := by
  intro replicas isNil hasShard shard emptyID hash
  vcgen [legacyShardFixed]
  all_goals go_auto
  -- The hash path, as in legacyShard.correct.
  case vc9 =>
    obtain ⟨⟨hr0, hr1⟩, _⟩ := ‹(0 < replicas.toInt ∧ replicas.toInt ≤ 2147483647) ∧ _›
    intro hc
    have h2 : (conv replicas : UInt32).toNat = 0 := by rw [hc]; rfl
    rw [conv_int64_uint32 _ (by omega) (by omega)] at h2
    omega
  case vc10 =>
    obtain ⟨⟨hr0, hr1⟩, _⟩ := ‹(0 < replicas.toInt ∧ replicas.toInt ≤ 2147483647) ∧ _›
    subst_vars
    have hm : (hash % (conv replicas : UInt32)).toNat < replicas.toInt.toNat := by
      rw [UInt32.toNat_mod, conv_int64_uint32 _ (by omega) (by omega)]
      exact Nat.mod_lt _ (by omega)
    rw [conv_int32_int64, conv_uint32_int32 _ (by omega)]
    omega
  case vc11 =>
    obtain ⟨⟨hr0, hr1⟩, _⟩ := ‹(0 < replicas.toInt ∧ replicas.toInt ≤ 2147483647) ∧ _›
    subst_vars
    have hm : (hash % (conv replicas : UInt32)).toNat < replicas.toInt.toNat := by
      rw [UInt32.toNat_mod, conv_int64_uint32 _ (by omega) (by omega)]
      exact Nat.mod_lt _ (by omega)
    rw [conv_int32_int64, conv_uint32_int32 _ (by omega)]
    omega
go_spec legacyShardFixed.correct

theorem roundRobinShardFixed.correct : roundRobinShardFixed.spec := by
  intro replicas hasShard shard clusterIndex
  go_verify [roundRobinShardFixed]
go_spec roundRobinShardFixed.correct

end Verify.Sharding
