import Std

/-! Independent positional values and arithmetic invariants for the scalar base conversion. -/

namespace Base58

/-- The natural number represented by least-significant-first digits in a given radix. -/
def value (radix : Nat) : List Nat → Nat
  | [] => 0
  | digit :: digits => digit + radix * value radix digits

/-- The natural number represented by the big-endian input bytes. -/
def inputValue (bytes : List (BitVec 8)) : Nat :=
  value 256 (bytes.reverse.map BitVec.toNat)

/-- One multiplication by 256 and addition of a carry, leaving the high carry separate. -/
def propagate (carry : Nat) : List Nat → List Nat × Nat
  | [] => ([], carry)
  | digit :: digits =>
    let total := digit * 256 + carry
    let rest := propagate (total / 58) digits
    (total % 58 :: rest.1, rest.2)

/-- Propagating a byte retains the existing number of digit positions. -/
theorem propagate_length (digits : List Nat) (carry : Nat) :
    (propagate carry digits).1.length = digits.length := by
  induction digits generalizing carry with
  | nil => rfl
  | cons digit digits induction => simpa [propagate] using induction ((digit * 256 + carry) / 58)
#print axioms propagate_length

/-- The low digits and the returned high carry represent exactly the multiplied input. -/
theorem propagate_value (digits : List Nat) (carry : Nat) :
    value 58 (propagate carry digits).1 + 58 ^ digits.length * (propagate carry digits).2 =
      256 * value 58 digits + carry := by
  induction digits generalizing carry with
  | nil => simp [propagate, value]
  | cons digit digits induction =>
    have next := congrArg (58 * ·) (induction ((digit * 256 + carry) / 58))
    have division := Nat.mod_add_div (digit * 256 + carry) 58
    simp only [propagate, value, List.length_cons, Nat.pow_succ]
    simp only [Nat.mul_add, Nat.mul_assoc] at next ⊢
    rw [Nat.mul_left_comm (58 ^ digits.length) 58]
    omega
#print axioms propagate_value

/-- A base-58 digit and a byte-sized carry cannot overflow signed 32-bit arithmetic. -/
theorem intermediate_bound {digit carry : Nat} (digitBound : digit < 58)
    (carryBound : carry < 256) : digit * 256 + carry < 14848 := by
  omega
#print axioms intermediate_bound

/-- Every propagated digit is below 58, and the high carry is still below 256. -/
theorem propagate_bounds (digits : List Nat) (carry : Nat)
    (digitsBound : ∀ digit ∈ digits, digit < 58) (carryBound : carry < 256) :
    (∀ digit ∈ (propagate carry digits).1, digit < 58) ∧ (propagate carry digits).2 < 256 := by
  induction digits generalizing carry with
  | nil => simpa [propagate] using carryBound
  | cons digit digits induction =>
    have totalBound := intermediate_bound (digitsBound digit (by simp)) carryBound
    have nextBound : (digit * 256 + carry) / 58 < 256 := by omega
    obtain ⟨tailBound, highBound⟩ := induction ((digit * 256 + carry) / 58)
      (fun item member => digitsBound item (by simp [member])) nextBound
    refine ⟨?_, highBound⟩
    simp only [propagate, List.mem_cons]
    intro item member
    rcases member with rfl | member
    · exact Nat.mod_lt _ (by decide)
    · exact tailBound item member
#print axioms propagate_bounds

/-- The finite base-58 expansion of a high carry, omitting an absent carry. -/
def highDigits (carry : Nat) : List Nat :=
  if empty : carry = 0 then []
  else carry % 58 :: highDigits (carry / 58)
termination_by carry
decreasing_by exact Nat.div_lt_self (by omega) (by decide)

/-- Carry expansion preserves its positional value. -/
theorem highDigits_value (carry : Nat) : value 58 (highDigits carry) = carry := by
  induction carry using Nat.strongRecOn with
  | ind carry induction =>
    rw [highDigits]
    split
    · simp_all [value]
    · rename_i nonzero
      rw [value, induction (carry / 58) (Nat.div_lt_self (by omega) (by decide))]
      exact Nat.mod_add_div carry 58
#print axioms highDigits_value

/-- Carry expansion contains only valid base-58 digits. -/
theorem highDigits_bound (carry : Nat) : ∀ digit ∈ highDigits carry, digit < 58 := by
  induction carry using Nat.strongRecOn with
  | ind carry induction =>
    rw [highDigits]
    split
    · simp
    · rename_i nonzero
      intro digit member
      rcases List.mem_cons.mp member with rfl | member
      · exact Nat.mod_lt _ (by decide)
      · exact induction (carry / 58) (Nat.div_lt_self (by omega) (by decide)) digit member
#print axioms highDigits_bound

/-- Appending high digits shifts their value past every low digit. -/
theorem value_append (radix : Nat) (low high : List Nat) :
    value radix (low ++ high) = value radix low + radix ^ low.length * value radix high := by
  induction low with
  | nil => simp [value]
  | cons digit low induction =>
    simp only [List.cons_append, value, induction, List.length_cons, Nat.pow_succ]
    simp only [Nat.mul_add, Nat.mul_assoc]
    rw [Nat.mul_left_comm (radix ^ low.length) radix]
    omega
#print axioms value_append

/-- The digit transformation performed when one more byte is consumed. -/
def pushByte (digits : List Nat) (byte : Nat) : List Nat :=
  let result := propagate byte digits
  result.1 ++ highDigits result.2

/-- Consuming a byte multiplies the represented number by 256 and adds the byte. -/
theorem pushByte_value (digits : List Nat) (byte : Nat) :
    value 58 (pushByte digits byte) = 256 * value 58 digits + byte := by
  simp only [pushByte, value_append, propagate_length, highDigits_value]
  exact propagate_value digits byte
#print axioms pushByte_value

/-- Consuming a byte preserves the base-58 digit bound. -/
theorem pushByte_bound (digits : List Nat) (byte : Nat)
    (digitsBound : ∀ digit ∈ digits, digit < 58) (byteBound : byte < 256) :
    ∀ digit ∈ pushByte digits byte, digit < 58 := by
  intro digit member
  rcases List.mem_append.mp member with member | member
  · exact (propagate_bounds digits byte digitsBound byteBound).1 digit member
  · exact highDigits_bound _ digit member
#print axioms pushByte_bound

/-- Appending a byte to a big-endian byte string multiplies its value by 256. -/
theorem inputValue_append_byte (bytes : List (BitVec 8)) (byte : BitVec 8) :
    inputValue (bytes ++ [byte]) = 256 * inputValue bytes + byte.toNat := by
  simp [inputValue, value, Nat.add_comm]
#print axioms inputValue_append_byte

/-- The scalar conversion over mathematical digits, initialized with the kernel's zero digit. -/
def convert (bytes : List (BitVec 8)) : List Nat :=
  bytes.foldl (fun digits byte => pushByte digits byte.toNat) [0]

/-- Induction from the most significant end by appending one element at a time. -/
private theorem snoc_induction {α : Type} {property : List α → Prop}
    (nil : property []) (snoc : ∀ values value, property values → property (values ++ [value]))
    (values : List α) : property values := by
  have reversed : ∀ values : List α, property values.reverse := by
    intro values
    induction values with
    | nil => exact nil
    | cons value values induction => simpa using snoc values.reverse value induction
  simpa using reversed values.reverse
#print axioms snoc_induction

/-- The scalar conversion represents the input integer for every finite byte string. -/
theorem convert_value (bytes : List (BitVec 8)) : value 58 (convert bytes) = inputValue bytes := by
  induction bytes using snoc_induction with
  | nil => rfl
  | snoc bytes byte induction =>
    simp only [convert, List.foldl_append, List.foldl_cons, List.foldl_nil]
    rw [pushByte_value, inputValue_append_byte]
    exact congrArg (fun number => 256 * number + byte.toNat) induction
#print axioms convert_value

/-- Every output of the mathematical scalar conversion is a valid base-58 digit. -/
theorem convert_bound (bytes : List (BitVec 8)) : ∀ digit ∈ convert bytes, digit < 58 := by
  induction bytes using snoc_induction with
  | nil => simp [convert]
  | snoc bytes byte induction =>
    simpa [convert, List.foldl_append] using
      pushByte_bound (convert bytes) byte.toNat induction byte.isLt
#print axioms convert_bound

/-- The scalar conversion always retains at least one output digit, including empty input. -/
theorem convert_nonempty (bytes : List (BitVec 8)) : convert bytes ≠ [] := by
  induction bytes using snoc_induction with
  | nil => simp [convert]
  | snoc bytes byte induction =>
    have length := propagate_length (convert bytes) byte.toNat
    intro empty
    have pushed : pushByte (convert bytes) byte.toNat = [] := by
      simpa [convert, List.foldl_append] using empty
    have lowEmpty : (propagate byte.toNat (convert bytes)).1 = [] :=
      (List.append_eq_nil_iff.mp pushed).1
    have : (convert bytes).length = 0 := by rw [← length, lowEmpty]; rfl
    exact induction (List.length_eq_zero_iff.mp this)
#print axioms convert_nonempty

/-- A nonzero representation ends in a nonzero most significant digit. -/
def LastPositive (digits : List Nat) : Prop :=
  ∃ low high, digits = low ++ [high] ∧ 0 < high

/-- Zero has one digit; every other canonical representation has a positive highest digit. -/
def Canonical (digits : List Nat) : Prop := digits = [0] ∨ LastPositive digits

/-- A positive high carry contributes a positive highest digit. -/
theorem highDigits_last (carry : Nat) (positive : 0 < carry) :
    LastPositive (highDigits carry) := by
  induction carry using Nat.strongRecOn with
  | ind carry induction =>
    rw [highDigits, dite_eq_right (by omega)]
    by_cases small : carry / 58 = 0
    · refine ⟨[], carry % 58, ?_, ?_⟩
      · simp [small, highDigits]
      · have division := Nat.mod_add_div carry 58
        omega
    · obtain ⟨low, high, expansion, highPositive⟩ :=
        induction (carry / 58) (Nat.div_lt_self positive (by decide)) (by omega)
      exact ⟨carry % 58 :: low, high, by simp [expansion], highPositive⟩
#print axioms highDigits_last

/-- Propagating through adjacent digit blocks feeds the first block's carry into the second. -/
theorem propagate_append (low high : List Nat) (carry : Nat) :
    propagate carry (low ++ high) =
      let first := propagate carry low
      let second := propagate first.2 high
      (first.1 ++ second.1, second.2) := by
  induction low generalizing carry with
  | nil => rfl
  | cons digit low induction => simp [propagate, induction]
#print axioms propagate_append

/-- Prefixing lower digits preserves a positive highest digit. -/
theorem LastPositive.prepend {digits : List Nat} (positive : LastPositive digits)
    (low : List Nat) : LastPositive (low ++ digits) := by
  obtain ⟨middle, high, expansion, bounded⟩ := positive
  exact ⟨low ++ middle, high, by simp [expansion, List.append_assoc], bounded⟩
#print axioms LastPositive.prepend

/-- Consuming a byte never introduces a redundant most significant zero. -/
theorem pushByte_canonical (digits : List Nat) (byte : Nat) (canonical : Canonical digits) :
    Canonical (pushByte digits byte) := by
  rcases canonical with rfl | ⟨low, high, rfl, highPositive⟩
  · by_cases zero : byte = 0
    · left
      simp [pushByte, propagate, highDigits, zero]
    · right
      by_cases small : byte / 58 = 0
      · refine ⟨[], byte % 58, ?_, ?_⟩
        · simp [pushByte, propagate, small, highDigits]
        · have division := Nat.mod_add_div byte 58
          omega
      · simpa [pushByte, propagate] using
          (highDigits_last (byte / 58) (by omega)).prepend [byte % 58]
  · right
    have positive : 0 < (high * 256 + (propagate byte low).2) / 58 := by omega
    simpa [pushByte, propagate_append, propagate] using
      (highDigits_last _ positive).prepend
        ((propagate byte low).1 ++ [(high * 256 + (propagate byte low).2) % 58])
#print axioms pushByte_canonical

/-- The mathematical scalar conversion has the minimal digit count, with one digit for zero. -/
theorem convert_canonical (bytes : List (BitVec 8)) : Canonical (convert bytes) := by
  induction bytes using snoc_induction with
  | nil => exact Or.inl rfl
  | snoc bytes byte induction =>
    simpa [convert, List.foldl_append] using pushByte_canonical (convert bytes) byte.toNat induction
#print axioms convert_canonical

/-- Digits below their radix represent a number below the next power of that radix. -/
theorem value_lt_power (radix : Nat) (digits : List Nat)
    (bounded : ∀ digit ∈ digits, digit < radix) : value radix digits < radix ^ digits.length := by
  induction digits with
  | nil => simp [value]
  | cons digit digits induction =>
    have headBound := bounded digit (by simp)
    have tailBound := induction (fun item member => bounded item (by simp [member]))
    have multiplied := Nat.mul_le_mul_left radix (Nat.succ_le_of_lt tailBound)
    simp only [Nat.mul_succ] at multiplied
    simp only [value, List.length_cons, Nat.pow_succ]
    rw [Nat.mul_comm (radix ^ digits.length) radix]
    omega
#print axioms value_lt_power

/-- An input of `n` bytes represents a number strictly below `256^n`. -/
theorem inputValue_lt_power (bytes : List (BitVec 8)) :
    inputValue bytes < 256 ^ bytes.length := by
  have bounded : ∀ digit ∈ bytes.reverse.map BitVec.toNat, digit < 256 := by
    intro digit member
    obtain ⟨byte, _, rfl⟩ := List.mem_map.mp member
    exact byte.isLt
  simpa [inputValue] using value_lt_power 256 _ bounded
#print axioms inputValue_lt_power

/-- A hundred input bytes fit into 137 base-58 positions. -/
theorem hundred_bytes_bound : 256 ^ 100 < 58 ^ 137 := by decide +kernel
#print axioms hundred_bytes_bound

/-- Every remainder below a hundred satisfies the integer buffer-size formula. -/
theorem short_input_bound : ∀ size : Fin 100, 256 ^ size.val < 58 ^ (size.val * 137 / 100 + 1) :=
  by decide +kernel
#print axioms short_input_bound

/-- The public allocation formula bounds the value of every possible input length. -/
theorem buffer_power_bound (size : Nat) : 256 ^ size < 58 ^ (size * 137 / 100 + 1) := by
  have decomposition : size = 100 * (size / 100) + size % 100 := by omega
  have exponent : size * 137 / 100 + 1 =
      137 * (size / 100) + (size % 100 * 137 / 100 + 1) := by omega
  calc
    256 ^ size = (256 ^ 100) ^ (size / 100) * 256 ^ (size % 100) := by
      conv => lhs; rw [decomposition]
      rw [Nat.pow_add, Nat.pow_mul]
    _ ≤ (58 ^ 137) ^ (size / 100) * 256 ^ (size % 100) :=
      Nat.mul_le_mul_right _ (Nat.pow_le_pow_left (Nat.le_of_lt hundred_bytes_bound) _)
    _ < (58 ^ 137) ^ (size / 100) * 58 ^ (size % 100 * 137 / 100 + 1) :=
      Nat.mul_lt_mul_of_pos_left (short_input_bound ⟨size % 100, Nat.mod_lt _ (by decide)⟩)
        (Nat.pow_pos (by decide))
    _ = 58 ^ (size * 137 / 100 + 1) := by rw [← Nat.pow_mul, ← Nat.pow_add, ← exponent]
#print axioms buffer_power_bound

/-- The scalar digits fit the allocation formula, including the one digit for empty input. -/
theorem convert_length_bound (bytes : List (BitVec 8)) :
    (convert bytes).length ≤ bytes.length * 137 / 100 + 1 := by
  have numberBound := Nat.lt_trans (inputValue_lt_power bytes) (buffer_power_bound bytes.length)
  rw [← convert_value] at numberBound
  rcases convert_canonical bytes with zero | ⟨low, high, expansion, positive⟩
  · simp [zero]
  · rw [expansion, value_append] at numberBound
    simp only [value, Nat.mul_zero, Nat.add_zero] at numberBound
    have lower := Nat.mul_le_mul_left (58 ^ low.length) (Nat.succ_le_of_lt positive)
    simp only [Nat.mul_one] at lower
    have powers : 58 ^ low.length < 58 ^ (bytes.length * 137 / 100 + 1) := by omega
    have lengths := (Nat.pow_lt_pow_iff_right (by decide : 1 < 58)).mp powers
    simp only [expansion, List.length_append, List.length_singleton]
    omega
#print axioms convert_length_bound

end Base58
