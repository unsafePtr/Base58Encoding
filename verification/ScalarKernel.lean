import Extracted
import CIL
import CIL.Safety.LoopScaffold
import CIL.Safety.SpanContents
import Base58.Arithmetic

/-! Checked entry and loop states for the released Base58 scalar digit conversion. -/

open CIL.Safety
open CIL (W32)
namespace Base58Kernel

bind_entry entry (memory : Memory) (input output : SpanView)
    (formed : memory.WellFormed)
    (inputValid : input.validate memory = .ok ())
    (outputValid : output.validate memory = .ok ())
    (inputWidth : input.width = 1) (outputWidth : output.width = 1)
    (inputReadOnly : input.writable = false) (outputWritable : output.writable = true) :=
  Extracted.method0 with [.bufferSpan input, .bufferSpan output] from memory allocating formed
  simplifying [inputValid, outputValid, inputWidth, outputWidth, inputReadOnly, outputWritable]

bind_loop outer := Extracted.method0 [0]
bind_loop inner := Extracted.method0 [1]
bind_loop extension := Extracted.method0 [2]

/-- A natural number fitting a nonnegative int has its ordinary signed reading. -/
theorem word_value (number : Nat) (bounded : number < 2 ^ 31) :
    (BitVec.ofNat 32 number).toInt = number := by
  rw [BitVec.toInt_eq_toNat_of_lt, BitVec.toNat_ofNat,
    Nat.mod_eq_of_lt (by omega : number < 2 ^ 32)]
  simp only [BitVec.toNat_ofNat]
  omega
#print axioms word_value

/-- The compiled signed DivRem agrees with natural quotient and remainder for nonnegative ints. -/
theorem divide58 (number : Nat) (bounded : number < 2 ^ 31) :
    CIL.divRemBits true (BitVec.ofNat 32 number) 58 =
      .ok (BitVec.ofNat 32 (number / 58), BitVec.ofNat 32 (number % 58)) := by
  obtain ⟨divided, quotient, remainder⟩ := CIL.divRemBits_signed
    (left := BitVec.ofNat 32 number) (right := 58) (by decide) (by decide)
    (Or.inr (by decide))
  have quotientBound : number / 58 < 2 ^ 31 := by
    have := Nat.div_le_self number 58
    omega
  have remainderBound : number % 58 < 2 ^ 31 := by omega
  have quotientSame : (BitVec.ofNat 32 number).sdiv 58 = BitVec.ofNat 32 (number / 58) := by
    apply BitVec.eq_of_toInt_eq
    rw [quotient, word_value number bounded, word_value _ quotientBound]
    simp
  have remainderSame : (BitVec.ofNat 32 number).srem 58 = BitVec.ofNat 32 (number % 58) := by
    apply BitVec.eq_of_toInt_eq
    rw [remainder, word_value number bounded, word_value _ remainderBound]
    simp [Int.tmod_eq_emod_of_nonneg (Int.natCast_nonneg number)]
  rw [quotientSame, remainderSame] at divided
  exact divided
#print axioms divide58

/-- The six numeric homes allocated by the compiled method's frame. -/
structure Homes where
  count : Reference
  inputIndex : Reference
  carry : Reference
  digitIndex : Reference
  remainder : Reference
  extensionRemainder : Reference

/-- The running frame retains the input span and the addressed output argument. -/
def runningFrame (initial : Memory) (input output : SpanView) (homes : Homes) : Frame :=
  { entry.frame initial output homes.count homes.inputIndex homes.carry homes.digitIndex
      homes.remainder homes.extensionRemainder with
    locals := [.bytes .word32 homes.count, .span 1 false (some input),
      .bytes .word32 homes.inputIndex, .bytes .word32 homes.carry,
      .bytes .word32 homes.digitIndex, .bytes .word32 homes.remainder,
      .bytes .word32 homes.extensionRemainder, .span 1 true (some output)] }

attribute [local cil_loop_unfold] runningFrame

/-- The numeric values held in the compiled locals at a loop boundary. -/
structure Numbers where
  count : W32
  inputIndex : W32
  carry : W32
  digitIndex : W32
  remainder : W32
  extensionRemainder : W32

/-- Caller confinement and the numeric snapshots used to step every loop. -/
abbrev State (initial : Memory) (input output : SpanView) (base : Reference) (homes : Homes) :=
  FrameState [(base, output.length)] initial
    [.word32, .span 1 false, .word32, .word32, .word32, .word32, .word32, .span 1 true]
    Numbers (fun _ => (runningFrame initial input output homes).locals)
    (fun numbers => [some (.i32 numbers.count), none, some (.i32 numbers.inputIndex),
      some (.i32 numbers.carry), some (.i32 numbers.digitIndex), some (.i32 numbers.remainder),
      some (.i32 numbers.extensionRemainder), none])

/-- The outer loop compares the consumed byte count with the input length. -/
bind_cutpoint outerHeader (initial : Memory) (input output : SpanView)
    (base : Reference) (homes : Homes) (state : State initial input output base homes) :=
  Extracted.method0 at outer.latch matching (· matches .blt _)
  with runningFrame initial input output homes,
    [.scalar (.i32 (BitVec.ofNat 32 input.length)), .scalar (.i32 state.values.inputIndex)],
    state.memory

/-- The digit loop compares its position with the current digit count. -/
bind_cutpoint innerHeader (initial : Memory) (input output : SpanView)
    (base : Reference) (homes : Homes) (state : State initial input output base homes) :=
  Extracted.method0 at inner.latch matching (· matches .blt _)
  with runningFrame initial input output homes,
    [.scalar (.i32 state.values.count), .scalar (.i32 state.values.digitIndex)], state.memory

/-- The carry loop continues only while the carry is positive. -/
bind_cutpoint carryHeader (initial : Memory) (input output : SpanView)
    (base : Reference) (homes : Homes) (state : State initial input output base homes) :=
  Extracted.method0 at extension.latch matching (· matches .bgt _)
  with runningFrame initial input output homes,
    [.scalar (.i32 0), .scalar (.i32 state.values.carry)], state.memory

/-- A completed outer loop returns its stored digit count. -/
theorem outer_exit (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (state : State initial input output base homes)
    (atEnd : state.values.inputIndex = BitVec.ofNat 32 input.length)
    (post : Memory → List Value → Prop)
    (satisfied : post (leaveFrame (runningFrame initial input output homes) state.memory)
      [.scalar (.i32 state.values.count)]) :
    LoopTerminates Extracted.program 0 [.bufferSpan input, .bufferSpan output] post
      (outerHeader initial input output base homes state) := by
  have notLess : ¬ state.values.inputIndex.toInt < (BitVec.ofNat 32 input.length).toInt := by
    rw [atEnd]
    exact Int.lt_irrefl _
  rcases state with ⟨numbers, current, frame⟩
  cil_loop_finish [notLess, satisfied]
#print axioms outer_exit

/-- Finishing the existing digit positions transfers control to carry expansion. -/
theorem inner_exit (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (state : State initial input output base homes)
    (atEnd : state.values.digitIndex = state.values.count) :
    LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
      (innerHeader initial input output base homes state)
      (carryHeader initial input output base homes state) := by
  have notLess : ¬ state.values.digitIndex.toInt < state.values.count.toInt := by
    rw [atEnd]
    exact Int.lt_irrefl _
  rcases state with ⟨numbers, current, frame⟩
  cil_loop_steps [notLess]
#print axioms inner_exit

/-- Exhausting the carry advances to the next input byte without changing caller storage. -/
theorem carry_exit (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (state : State initial input output base homes)
    (formed : initial.WellFormed) (inputValid : input.validate initial = .ok ())
    (inputWidth : input.width = 1) (inputReadOnly : input.writable = false)
    (zero : state.values.carry = 0) :
    ∃ next : State initial input output base homes,
      next.values = { state.values with inputIndex := state.values.inputIndex + 1 } ∧
      MemoryBelow initial.nextIdentity state.memory next.memory ∧
      LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
        (carryHeader initial input output base homes state)
        (outerHeader initial input output base homes next) := by
  rcases state with ⟨numbers, current, frame⟩
  obtain ⟨updated, stored, updatedFrame, kept⟩ :=
    frame.store 2 (.i32 (numbers.inputIndex + 1)) rfl
  have valid := input.validate_preserved inputValid formed
    (show AllocationExtension initial updated from
      ⟨updatedFrame.confined.grows, updatedFrame.confined.allocations⟩)
  refine ⟨⟨{ numbers with inputIndex := numbers.inputIndex + 1 }, updated, updatedFrame⟩,
    rfl, kept, ?_⟩
  have notPositive : ¬ (0 : Int) < numbers.carry.toInt := by
    change numbers.carry = 0 at zero
    rw [zero]
    decide
  have inputLoaded : loadLocal updated (.span 1 false (some input)) = .ok (.bufferSpan input) := by
    simp [loadLocal, inputWidth, inputReadOnly, valid, checkedAt, Except.mapError]
    rfl
  cil_loop_steps [notPositive, stored, valid, inputLoaded]
#print axioms carry_exit

/-- Consuming the next byte initializes the carry and starts at the first output digit. -/
theorem outer_enter (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (state : State initial input output base homes)
    (inputWidth : input.width = 1) (inputReadOnly : input.writable = false)
    (inputValid : input.validate state.memory = .ok ())
    (beforeEnd : state.values.inputIndex.toInt < (BitVec.ofNat 32 input.length).toInt)
    (inside : state.values.inputIndex.toNat < input.length)
    (reference : Reference) (byte : BitVec 8)
    (element : input.element state.memory state.values.inputIndex.toNat = .ok reference)
    (loaded : loadValue state.memory (.address reference) 1 =
      .ok (.i32 (BitVec.ofNat 32 byte.toNat))) :
    ∃ next : State initial input output base homes,
      next.values = { state.values with carry := BitVec.ofNat 32 byte.toNat, digitIndex := 0 } ∧
      MemoryBelow initial.nextIdentity state.memory next.memory ∧
      LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
        (outerHeader initial input output base homes state)
        (innerHeader initial input output base homes next) := by
  rcases state with ⟨numbers, current, frame⟩
  obtain ⟨carried, carryStored, carryFrame, carryKept⟩ :=
    frame.store 3 (.i32 (BitVec.ofNat 32 byte.toNat)) rfl
  obtain ⟨updated, indexStored, updatedFrame, indexKept⟩ := carryFrame.store 4 (.i32 0) rfl
  have inputLoaded : loadLocal current (.span 1 false (some input)) = .ok (.bufferSpan input) := by
    simp [loadLocal, inputWidth, inputReadOnly, inputValid, checkedAt, Except.mapError]
    rfl
  refine ⟨⟨{ numbers with carry := BitVec.ofNat 32 byte.toNat, digitIndex := 0 },
    updated, updatedFrame⟩, rfl, carryKept.trans indexKept, ?_⟩
  cil_loop_steps [beforeEnd, inside, inputLoaded, inputValid, element, loaded,
    carryStored, indexStored]
#print axioms outer_enter

/-- A successful int local store exposes the exact four bytes written by DivRem's out argument. -/
theorem local_write {before after : Memory} {home : Reference} {value : W32}
    (writable : access before home 4 1 true = .ok ())
    (stored : storeLocal before (.bytes .word32 home) (.scalar (.i32 value)) =
      .ok (.bytes .word32 home, after)) :
    write before home (numberBytes value.toNat 4) 1 = .ok after := by
  obtain ⟨result, written, actual, _⟩ := store_numeric_local .word32 (.i32 value) value.toNat
    rfl writable
  rw [stored] at actual
  cases actual
  exact written
#print axioms local_write

/-- A positive high carry appends its remainder and continues with its quotient. -/
theorem carry_step (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (state : State initial input output base homes)
    (formed : initial.WellFormed) (outputValid : output.validate initial = .ok ())
    (outputWidth : output.width = 1) (outputWritable : output.writable = true)
    (outputBase : output.reference = .address base)
    (positive : 0 < state.values.carry.toNat) (carryBound : state.values.carry.toNat < 256)
    (room : state.values.count.toNat < output.length)
    (writable : Writable state.memory base 1 0 output.length) :
    ∃ next : State initial input output base homes, ∃ beforeWrite,
      next.values = { state.values with
        count := state.values.count + 1,
        carry := BitVec.ofNat 32 (state.values.carry.toNat / 58),
        extensionRemainder := BitVec.ofNat 32 (state.values.carry.toNat % 58) } ∧
      MemoryBelow initial.nextIdentity state.memory beforeWrite ∧
      write beforeWrite (base.element 1 state.values.count.toNat)
        (numberBytes (state.values.carry.toNat % 58) 1) 1 = .ok next.memory ∧
      LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
        (carryHeader initial input output base homes state)
        (carryHeader initial input output base homes next) := by
  rcases state with ⟨numbers, current, frame⟩
  dsimp only at positive carryBound room writable
  have old := SpanView.allocation_below outputValid formed outputBase
  obtain ⟨remainderMemory, remainderStored, remainderFrame, remainderKept⟩ :=
    frame.store 6 (.i32 (BitVec.ofNat 32 (numbers.carry.toNat % 58))) rfl
  have remainderWritten := local_write (frame.homes.writable_at (index := 6) rfl)
    remainderStored
  obtain ⟨carryMemory, carryStored, carryFrame, carryKept⟩ :=
    remainderFrame.store 3 (.i32 (BitVec.ofNat 32 (numbers.carry.toNat / 58))) rfl
  obtain ⟨beforeWrite, countStored, countFrame, countKept⟩ :=
    carryFrame.store 0 (.i32 (numbers.count + 1)) rfl
  have kept := (remainderKept.trans carryKept).trans countKept
  have available := writable.after_below kept old
  have ready : access beforeWrite (base.element 1 numbers.count.toNat) 1 1 true = .ok () := by
    simpa only [Nat.zero_add] using available numbers.count.toNat room
  obtain ⟨updated, written⟩ := write_succeeds
    (bytes := numberBytes (numbers.carry.toNat % 58) 1)
    (by simpa only [numberBytes_length] using ready)
  have updatedFrame := countFrame.write_element written
    (by simp : (base, 1 * output.length) ∈ [(base, output.length)]) room old
  have valid := output.validate_preserved outputValid formed
    (show AllocationExtension initial beforeWrite from
      ⟨countFrame.confined.grows, countFrame.confined.allocations⟩)
  have outputLoaded : loadLocal beforeWrite (.span 1 true (some output)) =
      .ok (.bufferSpan output) := by
    simp [loadLocal, outputWidth, outputWritable, valid, checkedAt, Except.mapError]
    rfl
  have targetForm := access_reference_valid _ _ _ _ _ ready
  have element : output.element beforeWrite numbers.count.toNat =
      .ok (base.element 1 numbers.count.toNat) := by
    simpa [SpanView.element, valid, room, outputBase, outputWidth, Reference.element,
      Nat.mul_comm, Bind.bind, Except.bind] using targetForm
  have carrySigned : numbers.carry.toInt = numbers.carry.toNat := by
    simpa only [BitVec.ofNat_toNat, BitVec.setWidth_eq] using
      word_value numbers.carry.toNat (by omega)
  have positiveSigned : (0 : Int) < numbers.carry.toInt := by omega
  have division := divide58 numbers.carry.toNat (by omega)
  simp only [BitVec.ofNat_toNat, BitVec.setWidth_eq] at division
  have remainderSmall : numbers.carry.toNat % 58 < 256 := by omega
  have remainderWide : numbers.carry.toNat % 58 < 2 ^ 32 := by omega
  have narrowed : ((BitVec.ofNat 32 (numbers.carry.toNat % 58)).setWidth 8).setWidth 32 =
      BitVec.ofNat 32 (numbers.carry.toNat % 58) := by
    apply BitVec.eq_of_toNat_eq
    simp [BitVec.toNat_setWidth, Nat.mod_eq_of_lt remainderSmall,
      Nat.mod_eq_of_lt remainderWide]
  have byteWritten : write beforeWrite (base.element 1 numbers.count.toNat)
      (numberBytes (BitVec.ofNat 32 (numbers.carry.toNat % 58)).toNat 1) 1 = .ok updated := by
    simpa only [BitVec.toNat_ofNat, Nat.mod_eq_of_lt remainderWide] using written
  refine ⟨⟨{ numbers with
    count := numbers.count + 1,
    carry := BitVec.ofNat 32 (numbers.carry.toNat / 58),
    extensionRemainder := BitVec.ofNat 32 (numbers.carry.toNat % 58) }, updated, updatedFrame⟩,
    beforeWrite, rfl, kept, written, ?_⟩
  cil_loop_steps [positiveSigned, division, remainderWritten, carryStored, countStored,
    outputLoaded, element, outputWidth, outputWritable, room, narrowed,
    step_stind_narrow_of_write .i1 byteWritten]
#print axioms carry_step

/-- A digit iteration performs its bounded multiply, division and in-place remainder write. -/
theorem inner_step (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (state : State initial input output base homes)
    (formed : initial.WellFormed) (outputValid : output.validate initial = .ok ())
    (outputWidth : output.width = 1) (outputWritable : output.writable = true)
    (outputBase : output.reference = .address base)
    (digit : BitVec 8) (digitBound : digit.toNat < 58)
    (carryBound : state.values.carry.toNat < 256)
    (beforeEnd : state.values.digitIndex.toInt < state.values.count.toInt)
    (inside : state.values.digitIndex.toNat < output.length)
    (writable : Writable state.memory base 1 0 output.length)
    (loaded : loadValue state.memory (.address (base.element 1 state.values.digitIndex.toNat)) 1 =
      .ok (.i32 (BitVec.ofNat 32 digit.toNat))) :
    ∃ next : State initial input output base homes, ∃ beforeWrite afterWrite,
      next.values = { state.values with
        carry := BitVec.ofNat 32 ((digit.toNat * 256 + state.values.carry.toNat) / 58),
        digitIndex := state.values.digitIndex + 1,
        remainder := BitVec.ofNat 32 ((digit.toNat * 256 + state.values.carry.toNat) % 58) } ∧
      MemoryBelow initial.nextIdentity state.memory beforeWrite ∧
      write beforeWrite (base.element 1 state.values.digitIndex.toNat)
        (numberBytes ((digit.toNat * 256 + state.values.carry.toNat) % 58) 1) 1 =
          .ok afterWrite ∧
      MemoryBelow initial.nextIdentity afterWrite next.memory ∧
      LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
        (innerHeader initial input output base homes state)
        (innerHeader initial input output base homes next) := by
  rcases state with ⟨numbers, current, frame⟩
  dsimp only at carryBound beforeEnd inside writable loaded
  let total := digit.toNat * 256 + numbers.carry.toNat
  have totalBound : total < 14848 := by dsimp only [total]; omega
  have totalWord : numbers.carry + (BitVec.ofNat 32 digit.toNat <<< 8) =
      BitVec.ofNat 32 total := by
    apply BitVec.eq_of_toNat_eq
    simp [BitVec.toNat_add, BitVec.toNat_shiftLeft, total, Nat.add_comm, Nat.shiftLeft_eq,
      Nat.mod_eq_of_lt (by omega : digit.toNat < 2 ^ 32)]
  have old := SpanView.allocation_below outputValid formed outputBase
  have ready : access current (base.element 1 numbers.digitIndex.toNat) 1 1 true = .ok () := by
    simpa only [Nat.zero_add] using writable numbers.digitIndex.toNat inside
  have valid := output.validate_preserved outputValid formed
    (show AllocationExtension initial current from
      ⟨frame.confined.grows, frame.confined.allocations⟩)
  have outputLoaded : loadLocal current (.span 1 true (some output)) =
      .ok (.bufferSpan output) := by
    simp [loadLocal, outputWidth, outputWritable, valid, checkedAt, Except.mapError]
    rfl
  have element : output.element current numbers.digitIndex.toNat =
      .ok (base.element 1 numbers.digitIndex.toNat) := by
    have targetForm := access_reference_valid _ _ _ _ _ ready
    simpa [SpanView.element, valid, inside, outputBase, outputWidth, Reference.element,
      Nat.mul_comm, Bind.bind, Except.bind] using targetForm
  obtain ⟨totalMemory, totalStored, totalFrame, totalKept⟩ :=
    frame.store 3 (.i32 (BitVec.ofNat 32 total)) rfl
  obtain ⟨remainderMemory, remainderStored, remainderFrame, remainderKept⟩ :=
    totalFrame.store 5 (.i32 (BitVec.ofNat 32 (total % 58))) rfl
  have remainderWritten := local_write (totalFrame.homes.writable_at (index := 5) rfl)
    remainderStored
  obtain ⟨beforeWrite, carryStored, carryFrame, carryKept⟩ :=
    remainderFrame.store 3 (.i32 (BitVec.ofNat 32 (total / 58))) rfl
  have kept := (totalKept.trans remainderKept).trans carryKept
  have available := writable.after_below kept old
  have beforeReady : access beforeWrite (base.element 1 numbers.digitIndex.toNat) 1 1 true =
      .ok () := by
    simpa only [Nat.zero_add] using available numbers.digitIndex.toNat inside
  obtain ⟨afterWrite, written⟩ := write_succeeds (bytes := numberBytes (total % 58) 1)
    (by simpa only [numberBytes_length] using beforeReady)
  have writtenFrame := carryFrame.write_element written
    (by simp : (base, 1 * output.length) ∈ [(base, output.length)]) inside old
  obtain ⟨updated, indexStored, updatedFrame, indexKept⟩ :=
    writtenFrame.store 4 (.i32 (numbers.digitIndex + 1)) rfl
  have beforeValid := output.validate_preserved outputValid formed
    (show AllocationExtension initial beforeWrite from
      ⟨carryFrame.confined.grows, carryFrame.confined.allocations⟩)
  have beforeLoaded : loadLocal beforeWrite (.span 1 true (some output)) =
      .ok (.bufferSpan output) := by
    simp [loadLocal, outputWidth, outputWritable, beforeValid, checkedAt, Except.mapError]
    rfl
  have beforeElement : output.element beforeWrite numbers.digitIndex.toNat =
      .ok (base.element 1 numbers.digitIndex.toNat) := by
    have targetForm := access_reference_valid _ _ _ _ _ beforeReady
    simpa [SpanView.element, beforeValid, inside, outputBase, outputWidth, Reference.element,
      Nat.mul_comm, Bind.bind, Except.bind] using targetForm
  have division := divide58 total (by omega)
  have remainderSmall : total % 58 < 256 := by omega
  have remainderWide : total % 58 < 2 ^ 32 := by omega
  have narrowed : ((BitVec.ofNat 32 (total % 58)).setWidth 8).setWidth 32 =
      BitVec.ofNat 32 (total % 58) := by
    apply BitVec.eq_of_toNat_eq
    simp [BitVec.toNat_setWidth, Nat.mod_eq_of_lt remainderSmall,
      Nat.mod_eq_of_lt remainderWide]
  have byteWritten : write beforeWrite (base.element 1 numbers.digitIndex.toNat)
      (numberBytes (BitVec.ofNat 32 (total % 58)).toNat 1) 1 = .ok afterWrite := by
    simpa only [BitVec.toNat_ofNat, Nat.mod_eq_of_lt remainderWide] using written
  refine ⟨⟨{ numbers with
    carry := BitVec.ofNat 32 (total / 58), digitIndex := numbers.digitIndex + 1,
    remainder := BitVec.ofNat 32 (total % 58) }, updated, updatedFrame⟩,
    beforeWrite, afterWrite, rfl, kept, written, indexKept, ?_⟩
  cil_loop_steps [beforeEnd, inside, outputLoaded, element, loaded, outputWidth, outputWritable,
    totalWord, totalStored, division, remainderWritten, carryStored, beforeLoaded, beforeElement,
    narrowed, step_stind_narrow_of_write .i1 byteWritten, indexStored]
#print axioms inner_step

/-- The caller supplies a valid byte destination with write authority over its complete extent. -/
structure Context (initial : Memory) (output : SpanView) (base : Reference) : Prop where
  formed : initial.WellFormed
  valid : output.validate initial = .ok ()
  width : output.width = 1
  mode : output.writable = true
  address : output.reference = .address base
  writable : Writable initial base 1 0 output.length

/-- Confinement keeps write authority over the destination at every loop boundary. -/
theorem Context.available {initial : Memory} {input output : SpanView} {base : Reference}
    {homes : Homes} (context : Context initial output base)
    (state : State initial input output base homes) :
    Writable state.memory base 1 0 output.length :=
  context.writable.after_confined state.frame.confined context.formed
#print axioms Context.available

/-- Adjacent checked paths compose with the sum of their finite execution costs. -/
theorem reaches_trans {program : CIL.Program} {method : Nat} {args : List Value}
    {first middle last : LoopState} (left : LoopReaches program method args first middle)
    (right : LoopReaches program method args middle last) :
    LoopReaches program method args first last := by
  obtain ⟨leftCost, _, leftPath, rfl⟩ := left
  obtain ⟨rightCost, _, rightPath, rfl⟩ := right
  exact ⟨leftCost + rightCost, _, leftPath.trans rightPath, rfl⟩
#print axioms reaches_trans

/-- The byte representation stored by the compiled kernel for mathematical digits. -/
def digitBytes (digits : List Nat) : List (BitVec 8) := digits.map (BitVec.ofNat 8)

/-- A successful append writes one digit and preserves every existing digit. -/
theorem append_contents {before after : Memory} {base : Reference} {digits : List Nat}
    {digit : Nat} (contents : Contents before base 1 (digitBytes digits))
    (bounded : digit < 256)
    (written : write before (base.element 1 digits.length) (numberBytes digit 1) 1 = .ok after) :
    Contents after base 1 (digitBytes (digits ++ [digit])) := by
  have encoded : write before (base.element 1 (digitBytes digits).length)
      (numberBytes (BitVec.ofNat 8 digit).toNat 1) 1 = .ok after := by
    simpa [digitBytes, Nat.mod_eq_of_lt bounded] using written
  have readback := write_readback _ _ _ _ _ encoded
  rw [show digitBytes (digits ++ [digit]) = digitBytes digits ++ [BitVec.ofNat 8 digit] by
    simp [digitBytes]]
  apply Contents.append.mpr
  constructor
  · apply contents.after_write_apart encoded
    simp [Apart, numberBytes_length]
  · intro index value found
    cases index with
    | zero =>
      simp only [List.getElem?_cons_zero, Option.some.injEq] at found
      subst value
      simpa using readback
    | succ index => simp at found
#print axioms append_contents

/-- Carry expansion terminates and appends exactly the mathematical high digits. -/
theorem carry_run (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (context : Context initial output base) (carry : Nat)
    (state : State initial input output base homes) (digits : List Nat)
    (count : state.values.count.toNat = digits.length)
    (carried : state.values.carry.toNat = carry) (bounded : carry < 256)
    (room : digits.length + (Base58.highDigits carry).length ≤ output.length)
    (contents : Contents state.memory base 1 (digitBytes digits)) :
    ∃ next : State initial input output base homes,
      next.values.count.toNat = (digits ++ Base58.highDigits carry).length ∧
      next.values.carry = 0 ∧ next.values.inputIndex = state.values.inputIndex ∧
      Contents next.memory base 1 (digitBytes (digits ++ Base58.highDigits carry)) ∧
      LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
        (carryHeader initial input output base homes state)
        (carryHeader initial input output base homes next) := by
  induction carry using Nat.strongRecOn generalizing state digits with
  | ind carry induction =>
    by_cases zero : carry = 0
    · have empty : Base58.highDigits carry = [] := by simp [Base58.highDigits, zero]
      refine ⟨state, ?_, ?_, rfl, ?_, loop_reaches_refl⟩
      · simpa [empty] using count
      · apply BitVec.eq_of_toNat_eq
        simpa [zero] using carried
      · simpa [empty] using contents
    · have expansion : Base58.highDigits carry =
          carry % 58 :: Base58.highDigits (carry / 58) := by
        rw [Base58.highDigits, dite_eq_right zero]
      have inside : state.values.count.toNat < output.length := by
        rw [expansion, List.length_cons] at room
        omega
      obtain ⟨next, beforeWrite, values, kept, written, path⟩ :=
        carry_step initial input output base homes state context.formed context.valid
          context.width context.mode context.address (by omega) (by omega) inside
          (context.available state)
      have old := SpanView.allocation_below context.valid context.formed context.address
      have beforeContents := contents.after_below kept old
      have written' : write beforeWrite (base.element 1 digits.length)
          (numberBytes (carry % 58) 1) 1 = .ok next.memory := by
        simpa only [count, carried] using written
      have appended := append_contents beforeContents (by omega : carry % 58 < 256) written'
      have small := output.length_bounded initial context.valid
      have nextCount : next.values.count.toNat = (digits ++ [carry % 58]).length := by
        rw [values]
        simp only [BitVec.toNat_add, show (1 : W32).toNat = 1 from rfl, count,
          List.length_append, List.length_singleton]
        omega
      have nextCarry : next.values.carry.toNat = carry / 58 := by
        rw [values]
        simp only [BitVec.toNat_ofNat, carried]
        omega
      have nextInput : next.values.inputIndex = state.values.inputIndex := by rw [values]
      have nextRoom : (digits ++ [carry % 58]).length +
          (Base58.highDigits (carry / 58)).length ≤ output.length := by
        simpa [expansion, Nat.add_assoc, Nat.add_comm, Nat.add_left_comm] using room
      obtain ⟨final, finalCount, finalCarry, finalInput, finalContents, rest⟩ :=
        induction (carry / 58) (Nat.div_lt_self (by omega) (by decide)) next
          (digits ++ [carry % 58]) nextCount nextCarry (by omega) nextRoom appended
      have same : (digits ++ [carry % 58]) ++ Base58.highDigits (carry / 58) =
          digits ++ Base58.highDigits carry := by simp [expansion, List.append_assoc]
      exact ⟨final, same ▸ finalCount, finalCarry, finalInput.trans nextInput,
        same ▸ finalContents, reaches_trans path rest⟩
#print axioms carry_run

/-- The existing-digit loop terminates and realizes the mathematical carry propagation. -/
theorem inner_run (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (context : Context initial output base) (remaining : List Nat)
    (state : State initial input output base homes) (low : List Nat) (carry : Nat)
    (count : state.values.count.toNat = low.length + remaining.length)
    (index : state.values.digitIndex.toNat = low.length)
    (carried : state.values.carry.toNat = carry) (carryBound : carry < 256)
    (digitBound : ∀ digit ∈ remaining, digit < 58)
    (fits : low.length + remaining.length ≤ output.length)
    (contents : Contents state.memory base 1 (digitBytes (low ++ remaining))) :
    ∃ next : State initial input output base homes,
      next.values.count = state.values.count ∧
      next.values.carry.toNat = (Base58.propagate carry remaining).2 ∧
      next.values.inputIndex = state.values.inputIndex ∧
      Contents next.memory base 1 (digitBytes (low ++ (Base58.propagate carry remaining).1)) ∧
      LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
        (innerHeader initial input output base homes state)
        (carryHeader initial input output base homes next) := by
  induction remaining generalizing state low carry with
  | nil =>
    have atEnd : state.values.digitIndex = state.values.count := by
      apply BitVec.eq_of_toNat_eq
      simp only [List.length_nil, Nat.add_zero] at count
      exact index.trans count.symm
    exact ⟨state, rfl, carried, rfl, contents,
      inner_exit initial input output base homes state atEnd⟩
  | cons digit remaining induction =>
    have digitSmall := digitBound digit (by simp)
    have byteSmall : digit < 256 := by omega
    have byteValue : (BitVec.ofNat 8 digit).toNat = digit := by
      exact Nat.mod_eq_of_lt byteSmall
    have found : (digitBytes (low ++ digit :: remaining))[low.length]? =
        some (BitVec.ofNat 8 digit) := by
      simp [digitBytes]
    have loaded : loadValue state.memory
        (.address (base.element 1 state.values.digitIndex.toNat)) 1 =
          .ok (.i32 (BitVec.ofNat 32 digit)) := by
      simpa [index, numericOfWidth, byteValue] using contents.load (by decide : ScalarWidth 1) found
    have small := output.length_bounded initial context.valid
    have inside : state.values.digitIndex.toNat < output.length := by
      simp only [List.length_cons] at fits
      omega
    have beforeEnd := int_lt (index := state.values.digitIndex) (count := state.values.count)
      (by simp only [List.length_cons] at count fits; omega)
      (by simp only [List.length_cons] at count; omega)
    obtain ⟨next, beforeWrite, afterWrite, values, kept, written, afterKept, path⟩ :=
      inner_step initial input output base homes state context.formed context.valid context.width
        context.mode context.address (BitVec.ofNat 8 digit) (by simpa [byteValue] using digitSmall)
        (by omega) beforeEnd inside (context.available state) (by simpa [byteValue] using loaded)
    let total := digit * 256 + carry
    have totalBound : total < 14848 := by dsimp only [total]; omega
    have remainderSmall : total % 58 < 256 := by omega
    have encoded : write beforeWrite (base.element 1 low.length)
        (numberBytes (BitVec.ofNat 8 (total % 58)).toNat 1) 1 = .ok afterWrite := by
      simpa only [byteValue, carried, index, BitVec.toNat_ofNat,
        Nat.mod_eq_of_lt remainderSmall] using written
    have old := SpanView.allocation_below context.valid context.formed context.address
    have updated :=
      ((contents.after_below kept old).write_element encoded).after_below afterKept old
    have replaced : (digitBytes (low ++ digit :: remaining)).set low.length
        (BitVec.ofNat 8 (total % 58)) = digitBytes ((low ++ [total % 58]) ++ remaining) := by
      simp [digitBytes, List.set_append_right, List.append_assoc]
    rw [replaced] at updated
    have nextCount : next.values.count.toNat = (low ++ [total % 58]).length + remaining.length := by
      rw [values]
      simpa [Nat.add_assoc, Nat.add_comm, Nat.add_left_comm] using count
    have nextIndex : next.values.digitIndex.toNat = (low ++ [total % 58]).length := by
      rw [values]
      simp only [BitVec.toNat_add, show (1 : W32).toNat = 1 from rfl, index,
        List.length_append, List.length_singleton]
      omega
    have nextCarry : next.values.carry.toNat = total / 58 := by
      rw [values]
      simp only [BitVec.toNat_ofNat, byteValue, carried]
      change total / 58 % 2 ^ 32 = total / 58
      omega
    obtain ⟨final, finalCount, finalCarry, finalInput, finalContents, rest⟩ :=
      induction next (low ++ [total % 58]) (total / 58) nextCount nextIndex nextCarry (by omega)
        (fun item member => digitBound item (by simp [member]))
        (by simpa [Nat.add_assoc, Nat.add_comm, Nat.add_left_comm] using fits) updated
    have countSame : next.values.count = state.values.count := by rw [values]
    have inputSame : next.values.inputIndex = state.values.inputIndex := by rw [values]
    refine ⟨final, finalCount.trans countSame, finalCarry, finalInput.trans inputSame, ?_,
      reaches_trans path rest⟩
    simpa [Base58.propagate, total, List.append_assoc] using finalContents
#print axioms inner_run

/-- Disjoint input contents remain readable while the compiled loop changes its destination. -/
theorem input_preserved (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (state : State initial input output base homes) (bytes : List (BitVec 8))
    (formed : initial.WellFormed) (contents : SpanContents initial input 1 bytes)
    (separate : ∀ source, input.reference = .address source →
      Apart source input.length (base, output.length)) :
    SpanContents state.memory input 1 bytes := by
  refine ⟨contents.elementWidth, contents.length, ?_⟩
  cases address : input.reference with
  | null => simpa only [address] using contents.contents
  | address source =>
    have readable : Contents initial source 1 bytes := by
      simpa only [address] using contents.contents
    apply readable.after_confined state.frame.confined formed
    intro region member
    simp only [List.mem_singleton] at member
    subst region
    simpa only [Nat.one_mul, contents.length] using separate source address
#print axioms input_preserved

/-- Every remaining byte is consumed, producing the mathematical scalar conversion. -/
theorem outer_run (initial : Memory) (input output : SpanView) (base : Reference)
    (homes : Homes) (context : Context initial output base) (bytes : List (BitVec 8))
    (inputValid : input.validate initial = .ok ()) (inputReadOnly : input.writable = false)
    (source : SpanContents initial input 1 bytes)
    (separate : ∀ reference, input.reference = .address reference →
      Apart reference input.length (base, output.length))
    (capacity : bytes.length * 137 / 100 + 1 ≤ output.length)
    (remaining : List (BitVec 8)) (processed : List (BitVec 8))
    (state : State initial input output base homes) (partition : bytes = processed ++ remaining)
    (index : state.values.inputIndex.toNat = processed.length)
    (count : state.values.count.toNat = (Base58.convert processed).length)
    (contents : Contents state.memory base 1 (digitBytes (Base58.convert processed))) :
    ∃ final : State initial input output base homes,
      final.values.inputIndex.toNat = bytes.length ∧
      final.values.count.toNat = (Base58.convert bytes).length ∧
      Contents final.memory base 1 (digitBytes (Base58.convert bytes)) ∧
      LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
        (outerHeader initial input output base homes state)
        (outerHeader initial input output base homes final) := by
  induction remaining generalizing processed state with
  | nil =>
    simp only [List.append_nil] at partition
    subst bytes
    exact ⟨state, index, count, contents, loop_reaches_refl⟩
  | cons byte remaining induction =>
    have size : bytes.length = processed.length + remaining.length + 1 := by
      simp [partition, Nat.add_assoc]
    have inputSmall := input.length_bounded initial inputValid
    have inside : state.values.inputIndex.toNat < input.length := by rw [source.length]; omega
    have inputCount : (BitVec.ofNat 32 input.length).toNat = input.length :=
      Nat.mod_eq_of_lt (by omega)
    have beforeEnd := int_lt (index := state.values.inputIndex)
      (count := BitVec.ofNat 32 input.length) (by simpa only [inputCount] using inputSmall)
      (by simpa only [inputCount] using inside)
    have currentValid := input.validate_preserved inputValid context.formed
      (show AllocationExtension initial state.memory from
        ⟨state.frame.confined.grows, state.frame.confined.allocations⟩)
    have currentSource := input_preserved initial input output base homes state bytes
      context.formed source separate
    have found : bytes[state.values.inputIndex.toNat]? = some byte := by simp [partition, index]
    obtain ⟨reference, element, loaded⟩ :=
      currentSource.load currentValid (by decide : ScalarWidth 1) found
    obtain ⟨started, startValues, startKept, startPath⟩ :=
      outer_enter initial input output base homes state source.elementWidth inputReadOnly
        currentValid beforeEnd inside reference byte element loaded
    have old := SpanView.allocation_below context.valid context.formed context.address
    have digitFit : (Base58.convert processed).length ≤ output.length := by
      have bound := Base58.convert_length_bound processed
      omega
    obtain ⟨propagated, propagatedCount, propagatedCarry, propagatedInput,
      propagatedContents, propagatePath⟩ :=
      inner_run initial input output base homes context (Base58.convert processed) started []
        byte.toNat (by simpa [startValues] using count) (by simp [startValues])
        (by simp [startValues]; have := byte.isLt; omega) byte.isLt (Base58.convert_bound processed)
        (by simpa using digitFit) (contents.after_below startKept old)
    let nextBytes := processed ++ [byte]
    have nextConversion : Base58.convert nextBytes =
        Base58.pushByte (Base58.convert processed) byte.toNat := by
      simp [nextBytes, Base58.convert, List.foldl_append]
    have nextBound : (Base58.convert nextBytes).length ≤ output.length := by
      have bound := Base58.convert_length_bound nextBytes
      have length : nextBytes.length = processed.length + 1 := by simp [nextBytes]
      omega
    have carryBound := (Base58.propagate_bounds (Base58.convert processed) byte.toNat
      (Base58.convert_bound processed) byte.isLt).2
    obtain ⟨extended, extendedCount, extendedCarry, extendedInput, extendedContents, extendPath⟩ :=
      carry_run initial input output base homes context
        (Base58.propagate byte.toNat (Base58.convert processed)).2 propagated
        (Base58.propagate byte.toNat (Base58.convert processed)).1
        (by simpa [propagatedCount, startValues, Base58.propagate_length] using count)
        propagatedCarry carryBound
        (by simpa [nextConversion, Base58.pushByte] using nextBound) propagatedContents
    obtain ⟨next, nextValues, nextKept, nextPath⟩ :=
      carry_exit initial input output base homes extended context.formed inputValid
        source.elementWidth inputReadOnly extendedCarry
    have sameIndex : extended.values.inputIndex = state.values.inputIndex := by
      rw [extendedInput, propagatedInput, startValues]
    have nextIndex : next.values.inputIndex.toNat = nextBytes.length := by
      rw [nextValues, sameIndex]
      simp only [BitVec.toNat_add, show (1 : W32).toNat = 1 from rfl, index]
      have length : nextBytes.length = processed.length + 1 := by simp [nextBytes]
      omega
    have nextCount : next.values.count.toNat = (Base58.convert nextBytes).length := by
      simpa only [nextValues, nextConversion, Base58.pushByte] using extendedCount
    have nextContents : Contents next.memory base 1 (digitBytes (Base58.convert nextBytes)) := by
      simpa only [nextConversion, Base58.pushByte] using extendedContents.after_below nextKept old
    obtain ⟨final, finalIndex, finalCount, finalContents, rest⟩ := induction nextBytes next
      (by simpa [nextBytes, List.append_assoc] using partition) nextIndex nextCount nextContents
    exact ⟨final, finalIndex, finalCount, finalContents,
      reaches_trans startPath (reaches_trans propagatePath
        (reaches_trans extendPath (reaches_trans nextPath rest)))⟩
#print axioms outer_run

/-- The released scalar kernel terminates and writes exactly the mathematical conversion. -/
theorem convert_kernel (initial : Memory) (input output : SpanView) (base : Reference)
    (bytes : List (BitVec 8)) (context : Context initial output base)
    (inputValid : input.validate initial = .ok ()) (inputReadOnly : input.writable = false)
    (source : SpanContents initial input 1 bytes)
    (separate : ∀ reference, input.reference = .address reference →
      Apart reference input.length (base, output.length))
    (capacity : bytes.length * 137 / 100 + 1 ≤ output.length) :
    ∃ fuel final,
      invoke Extracted.program fuel 0 [.bufferSpan input, .bufferSpan output] initial =
        .ok (final, [.scalar (.i32 (BitVec.ofNat 32 (Base58.convert bytes).length))]) ∧
      Contents final base 1 (digitBytes (Base58.convert bytes)) ∧
      Confined [(base, output.length)] initial final := by
  obtain ⟨home0, home2, home3, home4, home5, home6, entered, enter⟩ :=
    entry.checked initial input output context.formed inputValid context.valid source.elementWidth
      context.width inputReadOnly context.mode
  let homes : Homes := ⟨home0, home2, home3, home4, home5, home6⟩
  obtain ⟨countMemory, countStored, countFrame, _⟩ :=
    (enter.frame [(base, output.length)]).store 0 (.i32 1) rfl
  have available := context.writable.after_confined countFrame.confined context.formed
  have first : Writable countMemory base 1 0 1 := fun index bounded => available index (by omega)
  obtain ⟨zeroed, zeroWritten, baseForm, _, zeroContents⟩ := first.write_one (0 : BitVec 8)
  have zeroWrite : write countMemory (base.element 1 0) (numberBytes 0 1) 1 = .ok zeroed := by
    simpa using zeroWritten
  have old := SpanView.allocation_below context.valid context.formed context.address
  have zeroFrame := countFrame.write_element zeroWrite
    (by simp : (base, 1 * output.length) ∈ [(base, output.length)]) (by omega) old
  have assignedFrame := zeroFrame.set_local 1 (.span 1 false (some input))
  obtain ⟨started, indexStored, startedFrame, indexKept⟩ := assignedFrame.store 2 (.i32 0) rfl
  let start : State initial input output base homes :=
    ⟨⟨1, 0, 0, 0, 0, 0⟩, started, startedFrame⟩
  have outputValid := output.validate_preserved context.valid context.formed
    (show AllocationExtension initial countMemory from
      ⟨countFrame.confined.grows, countFrame.confined.allocations⟩)
  have outputLoaded : loadLocal countMemory (.span 1 true (some output)) =
      .ok (.bufferSpan output) := by
    simp [loadLocal, context.width, context.mode, outputValid, checkedAt, Except.mapError]
    rfl
  have outputElement : output.element countMemory 0 = .ok base := by
    simpa [SpanView.element, outputValid, context.address, context.width,
      show 0 < output.length by omega, Bind.bind, Except.bind] using baseForm
  have inputAfterWrite := input.validate_preserved inputValid context.formed
    (show AllocationExtension initial zeroed from
      ⟨zeroFrame.confined.grows, zeroFrame.confined.allocations⟩)
  have spanStored : storeLocal zeroed (.span 1 false (some ⟨.null, 0, 1, false⟩))
      (.bufferSpan input) = .ok (.span 1 false (some input), zeroed) := by
    simp [storeLocal, Value.hasUnspecified, source.elementWidth, inputReadOnly, inputAfterWrite,
      checkedAt, Except.mapError]
    rfl
  have inputAtStart := input.validate_preserved inputValid context.formed
    (show AllocationExtension initial started from
      ⟨startedFrame.confined.grows, startedFrame.confined.allocations⟩)
  have inputLoaded : loadLocal started (.span 1 false (some input)) = .ok (.bufferSpan input) := by
    simp [loadLocal, source.elementWidth, inputReadOnly, inputAtStart, checkedAt, Except.mapError]
    rfl
  have path : LoopReaches Extracted.program 0 [.bufferSpan input, .bufferSpan output]
      ⟨0, entry.frame initial output home0 home2 home3 home4 home5 home6, [], entered⟩
      (outerHeader initial input output base homes start) := by
    cil_loop_steps [start, homes, countStored, outputLoaded, outputElement, context.width,
      context.mode, show 0 < output.length by omega,
      step_stind_narrow_of_write .i1 (bits := 0) zeroWrite,
      spanStored, indexStored, inputLoaded, inputAtStart]
  obtain ⟨finished, finalIndex, finalCount, finalContents, rest⟩ :=
    outer_run initial input output base homes context bytes inputValid inputReadOnly source
      separate capacity bytes [] start rfl rfl rfl (zeroContents.after_below indexKept old)
  have leaving := finished.frame.leave enter.setup (runningFrame initial input output homes)
  have outputContents := finalContents.after_below leaving.2 old
  have inputSmall := input.length_bounded initial inputValid
  have atEnd : finished.values.inputIndex = BitVec.ofNat 32 input.length := by
    apply BitVec.eq_of_toNat_eq
    rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt (by omega : input.length < 2 ^ 32),
      source.length, finalIndex]
  have result : finished.values.count = BitVec.ofNat 32 (Base58.convert bytes).length := by
    rw [← finalCount]
    simp
  have terminates := outer_exit initial input output base homes finished atEnd
    (fun memory values =>
      values = [.scalar (.i32 (BitVec.ofNat 32 (Base58.convert bytes).length))] ∧
      Contents memory base 1 (digitBytes (Base58.convert bytes)) ∧
      Confined [(base, output.length)] initial memory)
    ⟨by rw [result], outputContents, leaving.1⟩
  obtain ⟨fuel, ⟨final, values⟩, executed, returned, stored, confined⟩ :=
    loop_reaches_terminates (reaches_trans path rest) terminates
  dsimp only at returned stored confined
  subst values
  exact ⟨fuel, final, invoke_of_run (by rfl) (by simp [cil_checked, inputValid, context.valid])
    enter.setup executed, stored, confined⟩
#print axioms convert_kernel

/-- The compiled scalar kernel produces canonical base-58 digits of the input integer. -/
theorem correctness (initial : Memory) (input output : SpanView) (base : Reference)
    (bytes : List (BitVec 8)) (context : Context initial output base)
    (inputValid : input.validate initial = .ok ()) (inputReadOnly : input.writable = false)
    (source : SpanContents initial input 1 bytes)
    (separate : ∀ reference, input.reference = .address reference →
      Apart reference input.length (base, output.length))
    (capacity : bytes.length * 137 / 100 + 1 ≤ output.length) :
    ∃ fuel final digits,
      invoke Extracted.program fuel 0 [.bufferSpan input, .bufferSpan output] initial =
        .ok (final, [.scalar (.i32 (BitVec.ofNat 32 digits.length))]) ∧
      Contents final base 1 (digitBytes digits) ∧
      Base58.value 58 digits = Base58.inputValue bytes ∧
      (∀ digit ∈ digits, digit < 58) ∧ Base58.Canonical digits ∧
      digits.length ≤ bytes.length * 137 / 100 + 1 ∧
      Confined [(base, output.length)] initial final := by
  obtain ⟨fuel, final, executed, contents, confined⟩ :=
    convert_kernel initial input output base bytes context inputValid inputReadOnly source
      separate capacity
  exact ⟨fuel, final, Base58.convert bytes, executed, contents, Base58.convert_value bytes,
    Base58.convert_bound bytes, Base58.convert_canonical bytes, Base58.convert_length_bound bytes,
    confined⟩
#print axioms correctness

end Base58Kernel
