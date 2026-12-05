------------------------------------------------------------------------------
--                                                                          --
--                         GNAT RUN-TIME COMPONENTS                         --
--                                                                          --
--                  S Y S T E M . O P T I O N A L _ P I N S                 --
--                                                                          --
--                                 B o d y                                  --
--                                                                          --
--             Copyright (C) 2026, Free Software Foundation, Inc.           --
--                                                                          --
-- GNAT is free software;  you can  redistribute it  and/or modify it under --
-- terms of the  GNU General Public License as published  by the Free Soft- --
-- ware  Foundation;  either version 3,  or (at your option) any later ver- --
-- sion.  GNAT is distributed in the hope that it will be useful, but WITH- --
-- OUT ANY WARRANTY;  without even the  implied warranty of MERCHANTABILITY --
-- or FITNESS FOR A PARTICULAR PURPOSE.                                     --
--                                                                          --
-- As a special exception under Section 7 of GPL version 3, you are granted --
-- additional permissions described in the GCC Runtime Library Exception,   --
-- version 3.1, as published by the Free Software Foundation.               --
--                                                                          --
-- You should have received a copy of the GNU General Public License and    --
-- a copy of the GCC Runtime Library Exception along with this program;     --
-- see the files COPYING3 and COPYING.RUNTIME respectively.  If not, see    --
-- <http://www.gnu.org/licenses/>.                                          --
--                                                                          --
-- GNAT was originally developed  by the GNAT team at  New York University. --
-- Extensive contributions were provided by Ada Core Technologies Inc.      --
--                                                                          --
------------------------------------------------------------------------------

with Ada.Unchecked_Conversion;
with Interfaces;              use Interfaces;
with System.CRTL;
with System.OS_Locks;
with System.Storage_Elements; use System.Storage_Elements;

package body System.Optional_Pins is

   use type System.CRTL.size_t;

   -----------
   -- Locks --
   -----------

   --  The locks of the shared mode are POSIX mutexes, used directly (not
   --  through the soft links for RTS locks, which are installed only by the
   --  tasking run time): the shared mode is also used by programs without
   --  the tasking run time when a thread other than the first one uses
   --  optional objects (see Sequential mode). An RTS_Lock is a mutex on the
   --  targets of this unit (POSIX threads), which is also what the tasking
   --  run time uses for its RTS locks; none of the critical sections is an
   --  abort completion point (see the spec).

   function pthread_mutex_init
     (Mutex : Address; Attr : Address) return Integer;
   pragma Import (C, pthread_mutex_init, "pthread_mutex_init");

   function pthread_mutex_lock (Mutex : Address) return Integer;
   pragma Import (C, pthread_mutex_lock, "pthread_mutex_lock");

   function pthread_mutex_unlock (Mutex : Address) return Integer;
   pragma Import (C, pthread_mutex_unlock, "pthread_mutex_unlock");

   procedure Init_Lock (L : Address);
   procedure Acquire_Lock (L : Address);
   procedure Release_Lock (L : Address);
   pragma Inline (Acquire_Lock);
   pragma Inline (Release_Lock);
   --  Initialize, acquire and release the mutex at address L

   procedure Init_Lock (L : Address) is
      Ignore : Integer;
   begin
      Ignore := pthread_mutex_init (L, Null_Address);
   end Init_Lock;

   procedure Acquire_Lock (L : Address) is
      Ignore : Integer;
   begin
      Ignore := pthread_mutex_lock (L);
   end Acquire_Lock;

   procedure Release_Lock (L : Address) is
      Ignore : Integer;
   begin
      Ignore := pthread_mutex_unlock (L);
   end Release_Lock;

   ------------
   -- Tables --
   ------------

   --  A table is an open-addressing hash table with linear probing, held in
   --  static entries while it has at most 3/4 of them used, and on the heap
   --  beyond (doubling when three quarters full, given back when empty).

   type Entry_Type is record
      Key      : Address;
      --  Address of the block, Null_Address for a free entry

      Count    : Natural;
      --  Number of pins of the block (positive for a used entry)

      Detached : Boolean;
      --  Set by Detach
   end record;

   Free_Entry : constant Entry_Type := (Null_Address, 0, False);

   type Index is mod 2 ** 32;
   --  Index of an entry in a table (the capacity is a power of 2)

   Max_Log : constant := 27;

   type Table_Type is array (Index range 0 .. 2 ** Max_Log - 1) of Entry_Type;
   type Table_Ptr is access all Table_Type;
   for Table_Ptr'Storage_Size use 0;
   pragma No_Strict_Aliasing (Table_Ptr);
   --  The entries of a table, static or on the heap (only a prefix of length
   --  Mask + 1 is used)

   function To_Table is new Ada.Unchecked_Conversion (Address, Table_Ptr);

   Inline_Log : constant := 6;

   type Inline_Entries is
     array (Index range 0 .. 2 ** Inline_Log - 1) of Entry_Type;
   --  The static entries of a table

   type Table_Desc is record
      Table : Address;
      --  The entries: Inline, or a heap table, or Null_Address before the
      --  first pin

      Inline : Address;
      --  The static entries of the table

      Mask : Index;
      --  Capacity minus 1 (0 before the first pin)

      Log : Natural;
      --  Log2 of the capacity

      Used : Index;
      --  Number of used entries
   end record;

   type Desc_Ptr is access all Table_Desc;
   for Desc_Ptr'Storage_Size use 0;

   function Hash (Key : Address) return Unsigned_64;
   pragma Inline (Hash);
   --  Fibonacci hashing of the address without its alignment bits (heap
   --  blocks are aligned on 16 bytes): the product by 2**64 / golden ratio,
   --  modulo 2**64, computed in 64 bits whatever the size of addresses. The
   --  high bits of the result are used (they depend on all the bits of the
   --  address).

   function Home (D : Desc_Ptr; H : Unsigned_64) return Index;
   pragma Inline (Home);
   --  Preferred index in D of a key of hash H

   procedure Find
     (D     : Desc_Ptr;
      Key   : Address;
      Pos   : out Index;
      Found : out Boolean);
   pragma Inline (Find);
   --  Look for Key in D. If found, set Pos to its entry and Found to True,
   --  otherwise set Pos to the free entry where Key would be inserted (if D
   --  is set up) and Found to False.

   function Grow (D : Desc_Ptr) return Boolean;
   --  Double the capacity of D (moving it to the heap). Return False, with D
   --  unchanged, if no memory is available.

   procedure Add
     (D         : Desc_Ptr;
      Key       : Address;
      OK        : out Boolean;
      New_Entry : out Boolean);
   --  Add a pin of Key to D, setting up D if needed. New_Entry is set if
   --  Key had no entry. OK is set to False, with D unchanged, if a new entry
   --  is needed and D cannot grow.

   procedure Remove_Pin (D : Desc_Ptr; Pos : Index; Removed : out Boolean);

   function Needs_Growth (D : Desc_Ptr) return Boolean;
   pragma Inline (Needs_Growth);
   --  True if the addition of a new key to D may allocate (grow the table)
   --  Remove a pin of the key of the used entry at Pos of D. Removed is set
   --  if this was the last pin of the key (its entry is then removed).

   procedure Remove (D : Desc_Ptr; Pos : Index);
   --  Remove the entry at Pos (backward-shift deletion, so that no probe
   --  sequence is broken), and give the heap table back when D is empty.

   ---------------
   -- Stack use --
   ---------------

   --  A stack overflow is detected by the guard page(s) below the stack of
   --  each thread: an access there raises Storage_Error (synchronously, at
   --  the faulting instruction). An overflow must not happen while an RTS
   --  lock is held (the lock would stay held), and Unpin must not fail at
   --  all (the pin would stay forever, see Unpin). So the stack is probed
   --  before the critical parts, deeper than they go:

   --  * Pin probes Pin_Depth bytes below its frame, in both modes, before
   --    anything is changed. This covers Pin itself when it does not
   --    allocate (the locks) and the Unpin of the pin: Unpin is called by
   --    the scope that holds the pin (its finalizer, on normal exit,
   --    exception or abort), so its stack pointer is at most the size of a
   --    finalizer frame below that of the Pin, and Unpin uses a small,
   --    bounded amount of stack (no recursion, the locks and free, a few
   --    hundred bytes in glibc, plus the abort signal handler of the tasking
   --    run time, which runs on the stack of the task) below Pin_Depth.
   --    Unpin does not probe: a successful Pin guarantees that its Unpin can
   --    run. Before an allocation (malloc of a table, of a bigger hash
   --    table, of the group stack, of the global area), Alloc_Depth bytes
   --    are probed, before any lock is taken: so a task with a small stack
   --    can pin while its tables are big enough (review 8: probing 16 KiB
   --    at every pin made a task of 24 KiB unable to pin at all).

   --  * Check_Release and Detach probe Lock_Depth bytes (they take locks
   --    but do not allocate; measured with glibc on x86-64: about a hundred
   --    bytes, but the abort signal handler of the tasking run time runs on
   --    the stack of the task and may interrupt them), and only when they
   --    have to take a lock: when the table of the task holds the block, or
   --    when the summary of another table does not exclude it (see Shared
   --    mode). So the release of a block that is not pinned, by the
   --    finalization of its owner while a stack overflow is propagated,
   --    does not fail, unless another table holds two blocks or more of the
   --    bucket of the block (one in 256), or one with its fingerprint.

   --  The probe touches the stack from the frame of the caller downwards,
   --  by steps smaller than a page (the guard is at least one page, and
   --  pages are at least 4 KiB on all targets): the first access below the
   --  stack is always in the guard, never beyond it (in the stack of another
   --  task, say). For that it calls Probe_Down recursively, each call with
   --  a frame of about Probe_Frame bytes: a call writes its return address
   --  at most one frame below the previous write, and the frame is touched
   --  at both ends before the next call. The stack pointer itself goes down
   --  by steps of one frame (a single big frame would move it 16 KiB below
   --  the last address known to be in the stack, beyond the guard page, and
   --  the frame of a signal handler could then be written there).

   --  Every address between the lowest address touched successfully by a
   --  thread and the top of its stack is in its stack (thread stacks are
   --  fixed mappings, and the stack of the environment task never shrinks):
   --  the lowest such address is kept, and nothing is touched again when
   --  the requested depth is above it, so the probe costs a comparison in
   --  the usual case. This assumes that a thread runs Ada code on a single
   --  stack, as the rest of the run time does.

   --  The changes of a table are ordered so that it is consistent at each
   --  call (only malloc and free are called, before and after the change),
   --  so a stack overflow there leaves no inconsistent state.

   Probe_Frame : constant := 1024;
   --  Size of the array in the frame of Probe_Down (the frame is a few words
   --  bigger, much smaller than a page in any case)

   Pin_Depth : constant := 3 * Probe_Frame;
   --  Depth probed by Pin

   Alloc_Depth : constant := 6 * Probe_Frame;
   --  Depth probed before an allocation (malloc: measured with glibc on
   --  x86-64, the first allocations of a new thread, which create its arena
   --  and map memory, with a mutex, use 1.7 KiB below the caller)

   Lock_Depth : constant := 3 * Probe_Frame;
   --  Depth probed by Check_Release and Detach before they take a lock

   Probed_Low : Integer_Address := Integer_Address'Last;
   pragma Thread_Local_Storage (Probed_Low);
   --  The lowest stack address touched by Probe_Down in the thread (or 'Last
   --  if none)

   function Probe_Down (Levels : Positive) return Integer_Address;
   pragma No_Inline (Probe_Down);
   --  Touch the stack below the frame of the caller, down to Levels frames
   --  of Probe_Frame bytes (see above), and return the lowest address
   --  touched. Raise Storage_Error (from the guard page) if the stack is
   --  not that deep.

   procedure Probe_Stack (Depth : Integer_Address);
   pragma Inline (Probe_Stack);
   --  Make sure that the stack has at least Depth bytes below the frame of
   --  the caller (see above): raise Storage_Error otherwise. Depth is a
   --  multiple of Probe_Frame.

   ----------------
   -- Probe_Down --
   ----------------

   function Probe_Down (Levels : Positive) return Integer_Address is
      Area : array (1 .. Probe_Frame) of Unsigned_8;
      pragma Volatile (Area);
      --  Area (Area'Last) is the highest address of the array, closest to
      --  the frame of the caller (the order of the components in memory is
      --  that of the indices, whatever the layout of the frame).

      Low : Integer_Address;

   begin
      Area (Area'Last)  := 0;
      Area (Area'First) := 0;

      if Levels = 1 then
         Low := To_Integer (Area (Area'First)'Address);
      else
         Low := Probe_Down (Levels - 1);
      end if;

      --  The frame is used after the call, so the call is not turned into
      --  a jump (which would reuse the frame)

      Area (Area'Last) := 0;
      return Low;
   end Probe_Down;

   -----------------
   -- Probe_Stack --
   -----------------

   procedure Probe_Stack (Depth : Integer_Address) is
      Here : aliased Unsigned_8;
      SP   : constant Integer_Address := To_Integer (Here'Address);
      --  An address in the current frame

   begin
      if SP < Probed_Low or else SP - Probed_Low < Depth then
         Probed_Low :=
           Integer_Address'Min
             (Probed_Low, Probe_Down (Positive (Depth / Probe_Frame)));
      end if;
   end Probe_Stack;

   ----------
   -- Hash --
   ----------

   function Hash (Key : Address) return Unsigned_64 is
   begin
      return Unsigned_64 (To_Integer (Key) / 16) * 16#9E37_79B9_7F4A_7C15#;
   end Hash;

   ----------
   -- Home --
   ----------

   function Home (D : Desc_Ptr; H : Unsigned_64) return Index is
   begin
      return Index (Shift_Right (H, 64 - D.Log));
   end Home;

   ----------
   -- Find --
   ----------

   procedure Find
     (D     : Desc_Ptr;
      Key   : Address;
      Pos   : out Index;
      Found : out Boolean)
   is
      T : constant Table_Ptr := To_Table (D.Table);
      I : Index;
   begin
      Pos   := 0;
      Found := False;

      if D.Mask = 0 then
         return;
      end if;

      I := Home (D, Hash (Key));

      loop
         if T (I).Key = Key then
            Pos   := I;
            Found := True;
            return;

         elsif T (I).Key = Null_Address then
            Pos := I;
            return;
         end if;

         I := (I + 1) and D.Mask;
      end loop;
   end Find;

   ----------
   -- Grow --
   ----------

   function Grow (D : Desc_Ptr) return Boolean is
      Old_T    : constant Table_Ptr := To_Table (D.Table);
      Old_Mask : constant Index     := D.Mask;
      New_Cap  : constant Index     := 2 * (Old_Mask + 1);
      New_Log  : constant Natural   := D.Log + 1;
      New_Addr : Address;
      New_T    : Table_Ptr;
      I        : Index;

   begin
      if D.Log >= Max_Log then
         return False;
      end if;

      New_Addr :=
        System.CRTL.malloc
          (System.CRTL.size_t (New_Cap)
             * System.CRTL.size_t (Table_Type'Component_Size / Storage_Unit));

      if New_Addr = Null_Address then
         return False;
      end if;

      --  The new table is filled before D designates it, and the old one is
      --  given back after, so that D is always consistent (this code calls
      --  nothing but malloc and free: a stack overflow can only occur there)

      New_T := To_Table (New_Addr);

      for J in 0 .. New_Cap - 1 loop
         New_T (J) := Free_Entry;
      end loop;

      for J in 0 .. Old_Mask loop
         if Old_T (J).Key /= Null_Address then
            I := Index (Shift_Right (Hash (Old_T (J).Key), 64 - New_Log));

            while New_T (I).Key /= Null_Address loop
               I := (I + 1) and (New_Cap - 1);
            end loop;

            New_T (I) := Old_T (J);
         end if;
      end loop;

      D.Table := New_Addr;
      D.Mask  := New_Cap - 1;
      D.Log   := New_Log;

      if Old_T.all'Address /= D.Inline then
         System.CRTL.free (Old_T.all'Address);
      else
         for J in 0 .. Old_Mask loop
            Old_T (J) := Free_Entry;
         end loop;
      end if;

      return True;
   end Grow;

   ---------
   -- Add --
   ---------

   procedure Add
     (D         : Desc_Ptr;
      Key       : Address;
      OK        : out Boolean;
      New_Entry : out Boolean)
   is
      Found : Boolean;
      Pos   : Index;
      T     : Table_Ptr;

   begin
      if D.Mask = 0 then
         D.Table := D.Inline;
         D.Log   := Inline_Log;
         D.Mask  := 2 ** Inline_Log - 1;
      end if;

      Find (D, Key, Pos, Found);
      OK        := True;
      New_Entry := not Found;

      if Found then
         T := To_Table (D.Table);
         T (Pos).Count := T (Pos).Count + 1;

      else
         --  Keep the load factor at most 3/4

         if 4 * (D.Used + 1) > 3 * (D.Mask + 1) then
            if not Grow (D) then
               OK := False;
               return;
            end if;

            Find (D, Key, Pos, Found);
         end if;

         T := To_Table (D.Table);
         T (Pos) := (Key => Key, Count => 1, Detached => False);
         D.Used := D.Used + 1;
      end if;
   end Add;

   ------------------
   -- Needs_Growth --
   ------------------

   function Needs_Growth (D : Desc_Ptr) return Boolean is
   begin
      return D.Mask /= 0 and then 4 * (D.Used + 1) > 3 * (D.Mask + 1);
   end Needs_Growth;

   ------------
   -- Remove --
   ------------

   procedure Remove (D : Desc_Ptr; Pos : Index) is
      T    : constant Table_Ptr := To_Table (D.Table);
      Hole : Index := Pos;
      J    : Index := Pos;
      Hm   : Index;

   begin
      loop
         J := (J + 1) and D.Mask;
         exit when T (J).Key = Null_Address;

         --  The entry at J can fill the hole unless its preferred position
         --  lies cyclically in (Hole, J].

         Hm := Home (D, Hash (T (J).Key));

         if ((J - Hm) and D.Mask) >= ((J - Hole) and D.Mask) then
            T (Hole) := T (J);
            Hole := J;
         end if;
      end loop;

      T (Hole) := Free_Entry;
      D.Used := D.Used - 1;

      --  Give the heap table back when the last entry is removed

      if D.Used = 0 and then D.Table /= D.Inline then
         declare
            Heap : constant Address := D.Table;
         begin
            D.Table := D.Inline;
            D.Log   := Inline_Log;
            D.Mask  := 2 ** Inline_Log - 1;
            System.CRTL.free (Heap);
         end;
      end if;
   end Remove;

   ----------------
   -- Remove_Pin --
   ----------------

   procedure Remove_Pin (D : Desc_Ptr; Pos : Index; Removed : out Boolean) is
      T : constant Table_Ptr := To_Table (D.Table);
   begin
      if T (Pos).Count > 1 then
         T (Pos).Count := T (Pos).Count - 1;
         Removed := False;
      else
         Remove (D, Pos);
         Removed := True;
      end if;
   end Remove_Pin;

   --  The group stack (see Pin_Group): in thread-local storage while it
   --  has at most Small_Group entries, on the heap beyond

   type Group_Type is array (Natural range 0 .. 2 ** 27 - 1) of Address;
   type Group_Ptr is access all Group_Type;
   for Group_Ptr'Storage_Size use 0;
   pragma No_Strict_Aliasing (Group_Ptr);

   function To_Group is new Ada.Unchecked_Conversion (Address, Group_Ptr);

   Small_Group : constant := 16;

   type Small_Group_Type is array (0 .. Small_Group - 1) of Address;

   Small_Stack : Small_Group_Type := (others => Null_Address);
   pragma Thread_Local_Storage (Small_Stack);

   Group : Address := Null_Address;
   pragma Thread_Local_Storage (Group);
   --  Small_Stack'Address, a heap stack, or Null_Address before first use

   Group_Size : Natural := 0;
   pragma Thread_Local_Storage (Group_Size);
   --  Capacity of the group stack

   Group_Top : Natural := 0;
   pragma Thread_Local_Storage (Group_Top);
   --  Number of entries of the group stack

   ---------------------
   -- Sequential mode --
   ---------------------

   --  The table of the sequential mode, used by one thread at a time, its
   --  owner (see Enter_Sequential): it is not in thread-local storage, so
   --  the thread that switches to the shared mode can move it, and so that
   --  the threads of a program do not each carry a copy of its static
   --  entries (review 8)

   Seq_Inline : Inline_Entries := (others => (Null_Address, 0, False));

   Seq : aliased Table_Desc :=
     (Table  => Null_Address,
      Inline => Null_Address,
      Mask   => 0,
      Log    => 0,
      Used   => 0);
   --  Inline is set when the table is first used

   function Seq_Desc return Desc_Ptr;
   pragma Inline (Seq_Desc);
   --  The table of the task, with its static entries

   function Seq_Desc return Desc_Ptr is
   begin
      if Seq.Mask = 0 then
         Seq.Inline := Seq_Inline'Address;
      end if;

      return Seq'Access;
   end Seq_Desc;

   -----------------
   -- Shared mode --
   -----------------

   --  Each task that holds pins owns a table, registered in a list that
   --  every task can walk: a task updates only its own table (no contention
   --  on the pins, which are by far the most frequent operations), and the
   --  release checks look up the block in the tables of all the tasks.

   --  A table has an RTS lock, taken by its owner to change it and by the
   --  other tasks to read it. For each of 256 buckets of hash values (the
   --  high bits of the hash of the key), it also has a summary of the keys
   --  of the bucket that it holds, written by the owner (under the lock,
   --  with release semantics) and read by the other tasks without the lock
   --  (with acquire semantics), in one atomic word: the number of keys (at
   --  most 255, which stands for 255 or more), and the exclusive or of the
   --  fingerprints of the keys (the low 24 bits of their hash, which are
   --  those of the address divided by 16). A task need not lock the table
   --  to look up a block if the summary of its bucket says that the table
   --  holds no key of the bucket, or a single key with another fingerprint
   --  (when a table holds a single key of the bucket, its fingerprint is
   --  the exclusive or). If a pin happened before a check (the two tasks
   --  synchronized in between), the check reads a summary written after the
   --  key was added and before it was removed, which counts the key: so the
   --  check does not skip the table, and finds the entry under the lock.
   --  The owner of a table reads its own table without the lock (only the
   --  owner changes the keys).

   --  A task owns a table while it holds pins: it claims one (preferably
   --  the one it used last) when it takes its first pin. When it removes its
   --  last pin, it does not give the table back but marks it idle, and it
   --  takes it again with a compare-and-swap on the table (next to its
   --  lock, which it writes anyway) at its next first pin: a task that takes
   --  and removes a single pin again and again does not write any location
   --  shared by the tasks (Pins_In_Use in particular, which is read by all
   --  the release checks of the compiled code). An idle table may be
   --  taken by another task that claims a table, and it is given back by the
   --  release checks of the tasks (Check_Release and Detach, which walk all
   --  the tables) when they see it idle twice: the first one marks it, the
   --  second one frees it if it is still marked (the owner clears the mark
   --  when it takes the table again). So the tables of terminated tasks are
   --  reused, and Pins_In_Use goes back to zero after the last pin has been
   --  removed, the second release check after it (or at once if no task has
   --  pinned anything). Tables are never freed (other tasks may be walking
   --  the list).

   --  The state of a table (its Owner component) is Free, Active (owned by
   --  a task that may hold pins in it), Idle (owned, no pin) or Marked
   --  (Idle, seen by a release check). Only the owner changes an Active
   --  table (to Idle, after its last unpin); every other change is a
   --  compare-and-swap. Pins_In_Use is the number of tables that are not
   --  Free, except for transient differences that are on the safe side: it
   --  is incremented after a table becomes Active from Free but before the
   --  first pin is added, and decremented after a table becomes Free (from
   --  Marked). A table holds entries only while it is Active, and it stays
   --  counted until it becomes Free again, which requires its owner to have
   --  removed all its pins: so if a task holds a pin (added after its table
   --  was counted), Pins_In_Use is not zero from the increment that counted
   --  the table until after the pin is removed; a task that synchronized
   --  with the holder after the pin was added (and before it was removed)
   --  reads Pins_In_Use after the increment in its modification order, and
   --  before the matching decrement, and sees a nonzero value.

   --  A detached block (see Detach) is freed by the task that removes its
   --  last pin in the program. The marking of the entries of a block as
   --  detached, and the removal of the last pin of an entry marked detached
   --  (with the lookup of the block in the other tables, to know whether
   --  this was the last pin of the program), are done under a global lock,
   --  Detach_Lock, so that exactly one task frees the block. No pin is ever
   --  added to a detached block (its owner is null).

   --  The order of the locks is: Detach_Lock, then the lock of a table.
   --  Apart from that, only one lock is held at a time.

   Bucket_Bits : constant := 8;

   type Bucket_Words is array (0 .. 2 ** Bucket_Bits - 1) of Unsigned_32;

   type Task_Table is record
      Lock : aliased System.OS_Locks.RTS_Lock;
      --  Protects Desc and the entries

      Desc : aliased Table_Desc;
      --  The table

      Owner : Unsigned_32;
      --  The state of the table: Free, Active, Idle or Marked (atomic)

      Next : Address;
      --  The next table of the list (set before the table is published)

      Counts : Bucket_Words;
      --  Number of entries of each bucket (used by the owner only, under
      --  the lock)

      Summary : Bucket_Words;
      --  Summary of the keys of each bucket (see above): the exclusive or of
      --  their fingerprints times 256, plus Min (Counts (B), 255) (written
      --  under the lock, read without it, atomically)

      Inline : Inline_Entries;
      --  The static entries of the table
   end record;

   type Task_Table_Ptr is access all Task_Table;
   for Task_Table_Ptr'Storage_Size use 0;
   pragma No_Strict_Aliasing (Task_Table_Ptr);

   function To_Task_Table is
     new Ada.Unchecked_Conversion (Address, Task_Table_Ptr);

   type Global_Area is record
      Detach_Lock : aliased System.OS_Locks.RTS_Lock;
   end record;

   type Global_Area_Ptr is access all Global_Area;
   for Global_Area_Ptr'Storage_Size use 0;
   pragma No_Strict_Aliasing (Global_Area_Ptr);

   function To_Global is
     new Ada.Unchecked_Conversion (Address, Global_Area_Ptr);

   Mode_Unknown    : constant := 0;
   Mode_Sequential : constant := 1;
   Mode_Shared     : constant := 2;
   Mode_Switching  : constant := 3;

   Mode : Unsigned_8 := Mode_Unknown;
   pragma Volatile (Mode);
   --  Accessed atomically only: Unknown until the first operation, then
   --  Sequential, then possibly Switching (while a thread moves the pins of
   --  the owner of the sequential mode to the shared mode) and Shared

   State_Free   : constant := 0;
   State_Active : constant := 1;
   State_Idle   : constant := 2;
   State_Marked : constant := 3;
   --  The states of a table (see above)

   Seq_Owner : Integer_Address := 0;
   pragma Volatile (Seq_Owner);
   --  In the sequential mode, the identity of the thread that owns the
   --  sequential table (the address of its Pin_Count, in thread-local
   --  storage), set before Mode, accessed atomically

   Owner_Mine : Address := Null_Address;
   --  The address of Mine in the thread-local storage of the owner (set
   --  before Mode), so that the thread that switches to the shared mode can
   --  give the owner the table where its pins are moved

   Seq_Busy : Unsigned_8 := 0;
   pragma Volatile (Seq_Busy);
   --  Set (atomically) by the owner while it uses the sequential table

   Tasking_Present : Unsigned_8 := 0;
   pragma Volatile (Tasking_Present);
   --  Set (atomically) by Tasking_Init: the tasking run time is part of
   --  the program (when it is set before the first operation, the shared
   --  mode is chosen at once)

   Global : Address := Null_Address;
   --  The global area (on the heap) in the shared mode, set before Mode

   Tables : Address := Null_Address;
   --  The first table of the list (atomic)

   Mine : Address := Null_Address;
   pragma Thread_Local_Storage (Mine);
   --  The table owned by the task while Pin_Count is positive, otherwise
   --  the last table it owned (or Null_Address)

   Acquire : constant := 2;
   Release : constant := 3;
   Seq_Cst : constant := 5;

   function Load_8 (Ptr : Address; Model : Integer) return Unsigned_8;
   pragma Import (Intrinsic, Load_8, "__atomic_load_1");

   procedure Store_8 (Ptr : Address; Val : Unsigned_8; Model : Integer);
   pragma Import (Intrinsic, Store_8, "__atomic_store_1");

   function Load_32 (Ptr : Address; Model : Integer) return Unsigned_32;
   pragma Import (Intrinsic, Load_32, "__atomic_load_4");

   procedure Store_32 (Ptr : Address; Val : Unsigned_32; Model : Integer);
   pragma Import (Intrinsic, Store_32, "__atomic_store_4");

   function Add_Fetch_32
     (Ptr : Address; Val : Unsigned_32; Model : Integer) return Unsigned_32;
   pragma Import (Intrinsic, Add_Fetch_32, "__atomic_add_fetch_4");

   function Sub_Fetch_32
     (Ptr : Address; Val : Unsigned_32; Model : Integer) return Unsigned_32;
   pragma Import (Intrinsic, Sub_Fetch_32, "__atomic_sub_fetch_4");

   function Compare_Exchange_32
     (Ptr           : Address;
      Expected      : Address;
      Desired       : Unsigned_32;
      Weak          : Boolean;
      Success_Model : Integer;
      Failure_Model : Integer) return Boolean;
   pragma Import
     (Intrinsic, Compare_Exchange_32, "__atomic_compare_exchange_4");

   function Load_Address
     (Ptr : Address; Model : Integer) return Integer_Address;
   pragma Import (Intrinsic, Load_Address, "__atomic_load_n");

   function Compare_Exchange_Address
     (Ptr           : Address;
      Expected      : Address;
      Desired       : Integer_Address;
      Weak          : Boolean;
      Success_Model : Integer;
      Failure_Model : Integer) return Boolean;
   pragma Import
     (Intrinsic, Compare_Exchange_Address, "__atomic_compare_exchange_n");

   function Exchange_8
     (Ptr : Address; Val : Unsigned_8; Model : Integer) return Unsigned_8;
   pragma Import (Intrinsic, Exchange_8, "__atomic_exchange_1");

   function Compare_Exchange_8
     (Ptr           : Address;
      Expected      : Address;
      Desired       : Unsigned_8;
      Weak          : Boolean;
      Success_Model : Integer;
      Failure_Model : Integer) return Boolean;
   pragma Import
     (Intrinsic, Compare_Exchange_8, "__atomic_compare_exchange_1");

   function Enter_Sequential return Boolean;
   --  Called at the start of each operation (after the stack probe). If the
   --  mode is sequential and the current thread owns the sequential table
   --  (the first thread that used optional objects), set Seq_Busy and
   --  return True: the caller uses the sequential table and calls Leave_
   --  Sequential before it returns or raises an exception. Otherwise return
   --  False, in the shared mode: when another thread owns the sequential
   --  table, the mode is first switched to the shared mode (see Switch_To_
   --  Shared). Raise Storage_Error if the switch cannot allocate memory.

   pragma Inline (Enter_Sequential);

   function Enter_Sequential_Slow return Boolean;
   --  The part of Enter_Sequential that is not inlined: the first operation
   --  of the program, a switch in progress, another owner

   procedure Leave_Sequential;
   pragma Inline (Leave_Sequential);
   --  Clear Seq_Busy

   procedure Choose_Shared;
   --  Called at the first operation of the program if the tasking run time
   --  is part of it: choose the shared mode at once (allocate the global
   --  area). Raise Storage_Error if it cannot be allocated.

   procedure Switch_To_Shared;
   --  Called by a thread that does not own the sequential table, in the
   --  sequential mode: switch to the shared mode. The mode becomes Switching
   --  first, which stops the owner from starting an operation on the
   --  sequential table; then the pins of the owner (all the pins of the
   --  program, Pins_In_Use of them) are moved, once it has finished the
   --  operation it may be in (Seq_Busy), to a new table of the shared mode
   --  owned by the owner; then the mode becomes Shared. The handshake on
   --  Mode and Seq_Busy (each side writes its own flag, then reads the other
   --  one, with sequential consistency) guarantees that the owner never uses
   --  the sequential table after it has been moved, and that the pins it
   --  holds are moved (review 8: the switch made by Tasking_Init in the
   --  thread that called dlopen raced with the owner).

   procedure Tasking_Init;
   pragma Export (C, Tasking_Init, "__gnat_optional_pins_tasking_init");
   --  Called by System.Tasking.Initialization (through a weak reference, so
   --  that this unit is not linked into every program with tasking) when it
   --  installs the soft links for RTS locks, from a linker constructor of
   --  the tasking run time (before the elaboration of the program when the
   --  tasking run time is part of it, during dlopen when it is loaded with
   --  a shared library). Record that the tasking run time is present: if
   --  no operation has been made yet, the first one chooses the shared mode
   --  at once (so that the tasks of the program never have to switch, which
   --  allocates, possibly next to the guard page of a task whose stack
   --  overflows, from the finalization of its objects). Otherwise nothing
   --  is done here: the locks of the shared mode do not depend on the
   --  tasking run time, and the first operation of a task other than the
   --  owner of the sequential table switches to the shared mode (see
   --  Switch_To_Shared).

   function Bucket (Key : Address) return Natural;
   pragma Inline (Bucket);
   --  The bucket of Key

   function Fingerprint (Key : Address) return Unsigned_32;
   pragma Inline (Fingerprint);
   --  The fingerprint of Key (see above), less than 2 ** 24

   function First_Table return Task_Table_Ptr;
   pragma Inline (First_Table);
   --  The first table of the list (null if none)

   function Claim return Task_Table_Ptr;
   --  Claim a table for the task, which holds no pin, and make it Active:
   --  the one it owned last if it is not Active (no other task owns it),
   --  otherwise another one that is not Active, otherwise a new one. Raise
   --  Storage_Error if a new table cannot be allocated.

   function Take
     (T : Task_Table_Ptr; Counted : out Boolean) return Boolean;
   pragma Inline (Take);
   --  Make T Active if it is not, and return True; return False if it is
   --  Active (owned by another task). Counted is set if T was Idle or Marked
   --  (it is counted in Pins_In_Use), otherwise Pins_In_Use must be
   --  incremented by the caller.

   function Alloc_Table return Task_Table_Ptr;
   --  Allocate and initialize a new table, Active, not in the list. Return
   --  null if no memory is available.

   procedure Publish_Table (T : Task_Table_Ptr);
   --  Add T to the list of tables (Pins_In_Use is not changed)

   function New_Table return Task_Table_Ptr;
   --  Allocate a new table, Active, and add it to the list (Pins_In_Use is
   --  not changed). Return null if no memory is available.

   procedure Set_Idle (T : Task_Table_Ptr);
   pragma Inline (Set_Idle);
   --  Make T, the Active table of the task, which has no entry, Idle (the
   --  task removed its last pin)

   procedure Age (T : Task_Table_Ptr);
   pragma Inline (Age);
   --  Called by the release checks for each table T: if it is Idle, mark
   --  it; if it is Marked, make it Free and decrement Pins_In_Use

   procedure Lock (T : Task_Table_Ptr);
   procedure Unlock (T : Task_Table_Ptr);
   pragma Inline (Lock);
   pragma Inline (Unlock);
   --  Acquire and release the lock of table T

   procedure Note_Entry (T : Task_Table_Ptr; Key : Address; Added : Boolean);
   pragma Inline (Note_Entry);
   --  Update the count and the summary of the bucket of Key in T after the
   --  addition (Added) or the removal of an entry for Key (called with the
   --  lock of T held)

   function May_Hold
     (T : Task_Table_Ptr; B : Natural; F : Unsigned_32) return Boolean;
   pragma Inline (May_Hold);
   --  False if T holds no entry for the keys of bucket B and fingerprint F
   --  (as far as the current task can know: see above)

   function Own (T : Task_Table_Ptr) return Boolean;
   pragma Inline (Own);
   --  True if T is the Active table of the current task (which may then
   --  read it without the lock)

   function Pinned_In (T : Task_Table_Ptr; Key : Address) return Boolean;
   --  True if T holds an entry for Key (the lock of T is taken for the
   --  lookup)

   ------------
   -- Bucket --
   ------------

   function Bucket (Key : Address) return Natural is
   begin
      return Natural (Shift_Right (Hash (Key), 64 - Bucket_Bits));
   end Bucket;

   -----------------
   -- Fingerprint --
   -----------------

   function Fingerprint (Key : Address) return Unsigned_32 is
   begin
      return Unsigned_32 (Hash (Key) and 16#FF_FFFF#);
   end Fingerprint;

   ----------------------
   -- Enter_Sequential --
   ----------------------

   function Enter_Sequential return Boolean is
      Ignore : Unsigned_8;
   begin
      --  The common case, inlined in the operations: the mode is sequential
      --  and the current thread owns the sequential table (as below)

      if Load_8 (Mode'Address, Acquire) = Mode_Sequential
        and then Load_Address (Seq_Owner'Address, Acquire) =
                   To_Integer (Pin_Count'Address)
      then
         Ignore := Exchange_8 (Seq_Busy'Address, 1, Seq_Cst);

         if Load_8 (Mode'Address, Seq_Cst) = Mode_Sequential then
            return True;
         end if;

         Store_8 (Seq_Busy'Address, 0, Release);
      end if;

      return Enter_Sequential_Slow;
   end Enter_Sequential;

   ---------------------------
   -- Enter_Sequential_Slow --
   ---------------------------

   function Enter_Sequential_Slow return Boolean is
      Me       : constant Integer_Address := To_Integer (Pin_Count'Address);
      Expected : aliased Integer_Address;
      M        : Unsigned_8;
      Ignore   : Unsigned_8;

   begin
      loop
         M := Load_8 (Mode'Address, Acquire);

         case M is
            when Mode_Shared =>
               return False;

            --  The first operation of the program: the thread becomes the
            --  owner of the sequential table (another thread may have done
            --  so concurrently, then wait for the mode)

            when Mode_Unknown =>
               if Load_8 (Tasking_Present'Address, Acquire) /= 0 then
                  Choose_Shared;
               else
                  Expected := 0;

                  if Compare_Exchange_Address
                       (Seq_Owner'Address, Expected'Address, Me, False,
                        Seq_Cst, Seq_Cst)
                  then
                     Owner_Mine := Mine'Address;
                     Store_8 (Mode'Address, Mode_Sequential, Release);
                  end if;
               end if;

            when Mode_Switching =>
               null;

            when others =>
               if Load_Address (Seq_Owner'Address, Acquire) /= Me then
                  Switch_To_Shared;
                  return False;
               end if;

               --  Mark the table busy, then check that no switch has begun
               --  (see Switch_To_Shared)

               Ignore := Exchange_8 (Seq_Busy'Address, 1, Seq_Cst);

               if Load_8 (Mode'Address, Seq_Cst) = Mode_Sequential then
                  return True;
               end if;

               Store_8 (Seq_Busy'Address, 0, Release);
         end case;
      end loop;
   end Enter_Sequential_Slow;

   ----------------------
   -- Leave_Sequential --
   ----------------------

   procedure Leave_Sequential is
   begin
      Store_8 (Seq_Busy'Address, 0, Release);
   end Leave_Sequential;

   ----------------------
   -- Switch_To_Shared --
   ----------------------

   procedure Switch_To_Shared is
      G_Size     : constant System.CRTL.size_t :=
                     System.CRTL.size_t (Global_Area'Size / Storage_Unit);
      Expected   : aliased Unsigned_8 := Mode_Sequential;
      New_Global : Address;
      T          : Task_Table_Ptr;

   begin
      --  Everything that may fail is done before the mode changes: the
      --  stack probe, the allocations

      Probe_Stack (Alloc_Depth);
      New_Global := System.CRTL.malloc (G_Size);

      if New_Global = Null_Address then
         raise Storage_Error with "cannot allocate the pin table";
      end if;

      T := Alloc_Table;

      if T = null then
         System.CRTL.free (New_Global);
         raise Storage_Error with "cannot allocate the pin table";
      end if;

      if not Compare_Exchange_8
               (Mode'Address, Expected'Address, Mode_Switching, False,
                Seq_Cst, Seq_Cst)
      then
         --  Another thread switches (or has switched): wait for it

         System.CRTL.free (T.all'Address);
         System.CRTL.free (New_Global);

         while Load_8 (Mode'Address, Acquire) /= Mode_Shared loop
            null;
         end loop;

         return;
      end if;

      --  Wait for the owner to finish the operation it may be in: it starts
      --  no other one on the sequential table

      while Load_8 (Seq_Busy'Address, Seq_Cst) /= 0 loop
         null;
      end loop;

      Init_Lock (To_Global (New_Global).Detach_Lock'Address);
      Global := New_Global;

      --  In the sequential mode, Pins_In_Use is the number of pins of the
      --  owner, which holds them while they are moved: they are moved as
      --  they are (the hash function and the capacity are the same), its
      --  heap entries are taken over, its static entries are copied.

      if Pins_In_Use > 0 then
         if Seq.Table = Seq.Inline then
            T.Inline     := Seq_Inline;
            T.Desc.Table := T.Inline'Address;
         else
            T.Desc.Table := Seq.Table;
         end if;

         T.Desc.Mask := Seq.Mask;
         T.Desc.Log  := Seq.Log;
         T.Desc.Used := Seq.Used;

         for J in 0 .. T.Desc.Mask loop
            declare
               K : constant Address := To_Table (T.Desc.Table) (J).Key;
            begin
               if K /= Null_Address then
                  Note_Entry (T, K, Added => True);
               end if;
            end;
         end loop;

         Publish_Table (T);

         declare
            Owner_Table : Address;
            for Owner_Table'Address use Owner_Mine;
            pragma Import (Ada, Owner_Table);
         begin
            Owner_Table := T.all'Address;
         end;

         --  Pins_In_Use becomes the number of tables, never zero while a
         --  pin is held

         Pins_In_Use := 1;

      else
         System.CRTL.free (T.all'Address);
      end if;

      Seq_Inline := (others => Free_Entry);
      Seq        :=
        (Table  => Null_Address,
         Inline => Null_Address,
         Mask   => 0,
         Log    => 0,
         Used   => 0);

      Store_8 (Mode'Address, Mode_Shared, Release);
   end Switch_To_Shared;

   -------------------
   -- Choose_Shared --
   -------------------

   procedure Choose_Shared is
      G_Size     : constant System.CRTL.size_t :=
                     System.CRTL.size_t (Global_Area'Size / Storage_Unit);
      Expected   : aliased Unsigned_8 := Mode_Unknown;
      New_Global : Address;

   begin
      Probe_Stack (Alloc_Depth);
      New_Global := System.CRTL.malloc (G_Size);

      if New_Global = Null_Address then
         raise Storage_Error with "cannot allocate the pin table";
      end if;

      if Compare_Exchange_8
           (Mode'Address, Expected'Address, Mode_Switching, False,
            Seq_Cst, Seq_Cst)
      then
         Init_Lock (To_Global (New_Global).Detach_Lock'Address);
         Global := New_Global;
         Store_8 (Mode'Address, Mode_Shared, Release);

      --  Another task has done it concurrently (the caller waits for the
      --  mode)

      else
         System.CRTL.free (New_Global);
      end if;
   end Choose_Shared;

   ------------------
   -- Tasking_Init --
   ------------------

   procedure Tasking_Init is
   begin
      Store_8 (Tasking_Present'Address, 1, Release);
   end Tasking_Init;

   ---------
   -- Age --
   ---------

   procedure Age (T : Task_Table_Ptr) is
      Expected : aliased Unsigned_32;
      Ignore   : Unsigned_32;

   begin
      --  If a compare-and-swap fails, the owner (or another task) has taken
      --  the table again, or another release check has done the same step

      case Load_32 (T.Owner'Address, Acquire) is
         when State_Idle =>
            Expected := State_Idle;

            if Compare_Exchange_32
                 (T.Owner'Address, Expected'Address, State_Marked, False,
                  Acquire, Acquire)
            then
               null;
            end if;

         --  Free the table first, then decrement Pins_In_Use (the other
         --  order would leave a window where the owner may take the table
         --  again and pin while its count is missing)

         when State_Marked =>
            Expected := State_Marked;

            if Compare_Exchange_32
                 (T.Owner'Address, Expected'Address, State_Free, False,
                  Seq_Cst, Acquire)
            then
               Ignore := Sub_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
            end if;

         when others =>
            null;
      end case;
   end Age;

   -----------
   -- Claim --
   -----------

   function Claim return Task_Table_Ptr is
      T       : Task_Table_Ptr;
      Counted : Boolean;
      Ignore  : Unsigned_32;

   begin
      --  The table owned last, if no other task owns it, otherwise another
      --  one that no task owns, otherwise a new one (each is counted in
      --  Pins_In_Use before the first pin is added)

      if Mine /= Null_Address then
         T := To_Task_Table (Mine);

         if Take (T, Counted) then
            if not Counted then
               Ignore := Add_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
            end if;

            return T;
         end if;
      end if;

      T := First_Table;
      while T /= null loop
         if Take (T, Counted) then
            if not Counted then
               Ignore := Add_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
            end if;

            Mine := T.all'Address;
            return T;
         end if;

         T := To_Task_Table (T.Next);
      end loop;

      Probe_Stack (Alloc_Depth);
      T := New_Table;

      if T = null then
         raise Storage_Error with "cannot allocate a pin table";
      end if;

      Ignore := Add_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
      Mine   := T.all'Address;
      return T;
   end Claim;

   -----------------
   -- Alloc_Table --
   -----------------

   function Alloc_Table return Task_Table_Ptr is
      Size     : constant System.CRTL.size_t :=
                   System.CRTL.size_t (Task_Table'Size / Storage_Unit) + 64;
      New_Addr : Address;
      T        : Task_Table_Ptr;

   begin
      --  The table is followed by a cache line of padding, so that the
      --  lines it shares with other tables, written by other tasks, are as
      --  few as possible.

      New_Addr := System.CRTL.malloc (Size);

      if New_Addr = Null_Address then
         return null;
      end if;

      T := To_Task_Table (New_Addr);
      Init_Lock (T.Lock'Address);
      T.Inline  := (others => Free_Entry);
      T.Desc    :=
        (Table  => Null_Address,
         Inline => T.Inline'Address,
         Mask   => 0,
         Log    => 0,
         Used   => 0);
      T.Owner   := State_Active;
      T.Counts  := (others => 0);
      T.Summary := (others => 0);
      T.Next    := Null_Address;
      return T;
   end Alloc_Table;

   -------------------
   -- Publish_Table --
   -------------------

   procedure Publish_Table (T : Task_Table_Ptr) is
      Expected : aliased Integer_Address;
   begin
      --  Add the table at the head of the list (it is complete before it
      --  is published)

      loop
         Expected := Load_Address (Tables'Address, Acquire);
         T.Next   := To_Address (Expected);

         exit when Compare_Exchange_Address
                     (Tables'Address, Expected'Address,
                      To_Integer (T.all'Address), False, Seq_Cst, Seq_Cst);
      end loop;
   end Publish_Table;

   ---------------
   -- New_Table --
   ---------------

   function New_Table return Task_Table_Ptr is
      T : constant Task_Table_Ptr := Alloc_Table;
   begin
      if T /= null then
         Publish_Table (T);
      end if;

      return T;
   end New_Table;

   --------------
   -- Set_Idle --
   --------------

   procedure Set_Idle (T : Task_Table_Ptr) is
   begin
      Store_32 (T.Owner'Address, State_Idle, Release);
   end Set_Idle;

   ----------
   -- Take --
   ----------

   function Take
     (T : Task_Table_Ptr; Counted : out Boolean) return Boolean
   is
      Expected : aliased Unsigned_32;
   begin
      --  Retry while the state changes under us (Idle may become Marked or
      --  Marked Free concurrently)

      loop
         Expected := Load_32 (T.Owner'Address, Acquire);

         if Expected = State_Active then
            Counted := False;
            return False;
         end if;

         Counted := Expected /= State_Free;

         exit when Compare_Exchange_32
                     (T.Owner'Address, Expected'Address, State_Active, False,
                      Acquire, Acquire);
      end loop;

      return True;
   end Take;

   -----------------
   -- First_Table --
   -----------------

   function First_Table return Task_Table_Ptr is
   begin
      return
        To_Task_Table (To_Address (Load_Address (Tables'Address, Acquire)));
   end First_Table;

   ----------
   -- Lock --
   ----------

   procedure Lock (T : Task_Table_Ptr) is
   begin
      Acquire_Lock (T.Lock'Address);
   end Lock;

   --------------
   -- May_Hold --
   --------------

   function May_Hold
     (T : Task_Table_Ptr; B : Natural; F : Unsigned_32) return Boolean
   is
      W : constant Unsigned_32 := Load_32 (T.Summary (B)'Address, Acquire);
   begin
      case W and 255 is
         when 0      => return False;
         when 1      => return Shift_Right (W, 8) = F;
         when others => return True;
      end case;
   end May_Hold;

   ----------------
   -- Note_Entry --
   ----------------

   procedure Note_Entry (T : Task_Table_Ptr; Key : Address; Added : Boolean)
   is
      B : constant Natural := Bucket (Key);
   begin
      if Added then
         T.Counts (B) := T.Counts (B) + 1;
      else
         T.Counts (B) := T.Counts (B) - 1;
      end if;

      Store_32
        (T.Summary (B)'Address,
         Shift_Left (Shift_Right (T.Summary (B), 8) xor Fingerprint (Key), 8)
           or Unsigned_32'Min (T.Counts (B), 255),
         Release);
   end Note_Entry;

   ---------
   -- Own --
   ---------

   function Own (T : Task_Table_Ptr) return Boolean is
   begin
      return Pin_Count > 0 and then T.all'Address = Mine;
   end Own;

   ---------------
   -- Pinned_In --
   ---------------

   function Pinned_In (T : Task_Table_Ptr; Key : Address) return Boolean is
      Found : Boolean;
      Pos   : Index;
   begin
      Lock (T);
      Find (T.Desc'Access, Key, Pos, Found);
      Unlock (T);
      return Found;
   end Pinned_In;

   ------------
   -- Unlock --
   ------------

   procedure Unlock (T : Task_Table_Ptr) is
   begin
      Release_Lock (T.Lock'Address);
   end Unlock;

   -------------------
   -- Check_Release --
   -------------------

   procedure Check_Release (Block : Address) is
      Found : Boolean := False;
      Pos   : Index;

   begin
      if Block = Null_Address then
         return;
      end if;

      if Enter_Sequential then
         if Seq.Mask /= 0 then
            Find (Seq_Desc, Block, Pos, Found);
         end if;

         Leave_Sequential;

      else
         declare
            B : constant Natural     := Bucket (Block);
            F : constant Unsigned_32 := Fingerprint (Block);
            T : Task_Table_Ptr       := First_Table;
         begin
            while T /= null loop
               Age (T);

               --  The table of the task is read without the lock; the stack
               --  is probed before the lock of another table is taken.

               if Own (T) then
                  Find (T.Desc'Access, Block, Pos, Found);
                  exit when Found;

               elsif May_Hold (T, B, F) then
                  Probe_Stack (Lock_Depth);

                  if Pinned_In (T, Block) then
                     Found := True;
                     exit;
                  end if;
               end if;

               T := To_Task_Table (T.Next);
            end loop;
         end;
      end if;

      if Found then
         Raise_In_Use;
      end if;
   end Check_Release;

   ------------
   -- Detach --
   ------------

   function Detach (Block : Address) return Boolean is
      Found : Boolean := False;
      Pos   : Index;

   begin
      if Block = Null_Address then
         return False;
      end if;

      if Enter_Sequential then
         if Seq.Mask /= 0 then
            Find (Seq_Desc, Block, Pos, Found);

            if Found then
               To_Table (Seq.Table) (Pos).Detached := True;
            end if;
         end if;

         Leave_Sequential;
         return Found;
      end if;

      declare
         B    : constant Natural     := Bucket (Block);
         F    : constant Unsigned_32 := Fingerprint (Block);
         DL   : constant Address     :=
                  To_Global (Global).Detach_Lock'Address;
         T    : Task_Table_Ptr       := First_Table;
         Any  : Boolean              := False;
         Here : Boolean;

      begin
         --  Nothing to do (and no lock to take, so no stack to probe) unless
         --  a table may hold the block: the table of the task holds it, or
         --  the summary of another table does not exclude it. Detach is
         --  called by finalization, in particular while a stack overflow is
         --  being propagated: then the probe may fail, but only if the block
         --  is pinned (and the caller would raise Program_Error anyway), or
         --  if another table holds two keys or more of its bucket, or one
         --  key with its fingerprint.

         while T /= null loop
            Age (T);

            if not Any then
               if Own (T) then
                  Find (T.Desc'Access, Block, Pos, Any);
               else
                  Any := May_Hold (T, B, F);
               end if;
            end if;

            T := To_Task_Table (T.Next);
         end loop;

         if not Any then
            return False;
         end if;

         Probe_Stack (Lock_Depth);
         Acquire_Lock (DL);

         T := First_Table;
         while T /= null loop
            if May_Hold (T, B, F) then
               Lock (T);
               Find (T.Desc'Access, Block, Pos, Here);

               if Here then
                  To_Table (T.Desc.Table) (Pos).Detached := True;
                  Found := True;
               end if;

               Unlock (T);
            end if;

            T := To_Task_Table (T.Next);
         end loop;

         Release_Lock (DL);
      end;

      return Found;
   end Detach;

   ----------------
   -- Group_Mark --
   ----------------

   function Group_Mark return Natural is
   begin
      return Group_Top;
   end Group_Mark;

   ---------
   -- Pin --
   ---------

   procedure Pin (Block : Address) is
      OK         : Boolean;
      New_Entry  : Boolean;
      Sequential : Boolean;

   begin
      if Block = Null_Address then
         return;
      end if;

      --  Before anything is changed, make sure that the stack is deep enough
      --  for Pin and for the Unpin of the pin (see Stack use)

      Probe_Stack (Pin_Depth);
      Sequential := Enter_Sequential;

      --  Before an allocation (the table is three quarters full), probe the
      --  stack deeper, out of the operation (a Storage_Error must not leave
      --  the sequential table busy)

      if Sequential and then Needs_Growth (Seq_Desc) then
         Leave_Sequential;
         Probe_Stack (Alloc_Depth);
         Sequential := Enter_Sequential;
      end if;

      if Sequential then
         Add (Seq_Desc, Block, OK, New_Entry);

         if OK then
            Pins_In_Use := Pins_In_Use + 1;
         end if;

         Leave_Sequential;

         if not OK then
            raise Storage_Error with "too many optional objects in use";
         end if;

      else
         declare
            T : Task_Table_Ptr;
         begin
            if Pin_Count = 0 then
               T := Claim;
            else
               T := To_Task_Table (Mine);
            end if;

            --  Only the owner changes T: it is read without the lock

            if Needs_Growth (T.Desc'Access) then
               Probe_Stack (Alloc_Depth);
            end if;

            Lock (T);
            Add (T.Desc'Access, Block, OK, New_Entry);

            if OK and then New_Entry then
               Note_Entry (T, Block, Added => True);
            end if;

            Unlock (T);

            if not OK then
               if Pin_Count = 0 then
                  Set_Idle (T);
               end if;

               raise Storage_Error with "too many optional objects in use";
            end if;
         end;
      end if;

      Pin_Count := Pin_Count + 1;
   end Pin;

   procedure Pin_Group (Block : Address) is
      New_Addr : Address;
      Old      : Group_Ptr;

   begin
      if Block = Null_Address then
         return;
      end if;

      if Group_Size = 0 then
         Group      := Small_Stack'Address;
         Group_Size := Small_Group;
      end if;

      --  Double the capacity of a full stack

      if Group_Top = Group_Size then
         if 2 * Group_Size > Group_Type'Length then
            raise Storage_Error with "too many optional objects in use";
         end if;

         --  The stack first (see Stack use): Pin probes it too, but after
         --  this allocation

         Probe_Stack (Alloc_Depth);
         New_Addr :=
           System.CRTL.malloc
             (System.CRTL.size_t (2 * Group_Size)
                * System.CRTL.size_t (Address'Size / Storage_Unit));

         if New_Addr = Null_Address then
            raise Storage_Error;
         end if;

         Old := To_Group (Group);

         for J in 0 .. Group_Top - 1 loop
            To_Group (New_Addr) (J) := Old (J);
         end loop;

         declare
            Old_Addr : constant Address := Group;
         begin
            Group      := New_Addr;
            Group_Size := 2 * Group_Size;

            if Old_Addr /= Small_Stack'Address then
               System.CRTL.free (Old_Addr);
            end if;
         end;
      end if;

      Pin (Block);
      To_Group (Group) (Group_Top) := Block;
      Group_Top := Group_Top + 1;
   end Pin_Group;

   ------------------
   -- Raise_In_Use --
   ------------------

   procedure Raise_In_Use is
   begin
      raise Program_Error with "optional object is in use";
   end Raise_In_Use;

   -----------------
   -- Unpin_Group --
   -----------------

   procedure Unpin_Group (Mark : Natural) is
      Ignore : Boolean;
   begin
      while Group_Top > Mark loop
         Group_Top := Group_Top - 1;
         Ignore := Unpin (To_Group (Group) (Group_Top));
      end loop;

      --  Give the heap stack back when it is empty

      if Group_Top = 0
        and then Group /= Null_Address
        and then Group /= Small_Stack'Address
      then
         declare
            Old_Addr : constant Address := Group;
         begin
            Group      := Small_Stack'Address;
            Group_Size := Small_Group;
            System.CRTL.free (Old_Addr);
         end;
      end if;
   end Unpin_Group;

   -----------
   -- Unpin --
   -----------

   function Unpin (Block : Address) return Boolean is
      Found    : Boolean;
      Pos      : Index;
      Removed  : Boolean;
      Detached : Boolean;
      Last     : Boolean := False;

   begin
      if Block = Null_Address or else Pin_Count = 0 then
         return False;
      end if;

      --  Unpin cannot fail: no stack probe (see Stack use). A thread that
      --  holds pins owns the sequential table in the sequential mode, so
      --  Enter_Sequential does not switch or allocate here.

      if Enter_Sequential then
         declare
            D : constant Desc_Ptr := Seq_Desc;
         begin
            Find (D, Block, Pos, Found);

            if not Found then
               Leave_Sequential;
               return False;
            end if;

            Detached := To_Table (D.Table) (Pos).Detached;
            Remove_Pin (D, Pos, Removed);
            Last := Detached and then Removed;
            Pins_In_Use := Pins_In_Use - 1;
         end;

         Leave_Sequential;

      else
         declare
            T : constant Task_Table_Ptr := To_Task_Table (Mine);
         begin
            --  No stack probe: the Pin of the pin has made sure that the stack
            --  is deep enough for this (see Stack use), so Unpin cannot fail

            Lock (T);
            Find (T.Desc'Access, Block, Pos, Found);

            if not Found then
               Unlock (T);
               return False;
            end if;

            Detached := To_Table (T.Desc.Table) (Pos).Detached;

            if not Detached then
               Remove_Pin (T.Desc'Access, Pos, Removed);

               if Removed then
                  Note_Entry (T, Block, Added => False);
               end if;

               Unlock (T);

            --  The last pin of the entry of a detached block, under the
            --  global lock: if no other table holds the block, this is its
            --  last pin in the program.

            else
               Unlock (T);

               declare
                  B  : constant Natural := Bucket (Block);
                  DL : constant Address :=
                         To_Global (Global).Detach_Lock'Address;
                  U  : Task_Table_Ptr;
               begin
                  Acquire_Lock (DL);
                  Lock (T);
                  Find (T.Desc'Access, Block, Pos, Found);
                  Remove_Pin (T.Desc'Access, Pos, Removed);

                  if Removed then
                     Note_Entry (T, Block, Added => False);
                  end if;

                  Unlock (T);

                  if Removed then
                     Last := True;
                     U    := First_Table;

                     while U /= null loop
                        if U /= T
                          and then May_Hold (U, B, Fingerprint (Block))
                          and then Pinned_In (U, Block)
                        then
                           Last := False;
                           exit;
                        end if;

                        U := To_Task_Table (U.Next);
                     end loop;
                  end if;

                  Release_Lock (DL);
               end;
            end if;

            --  The table is kept (see Shared mode)

            if Pin_Count = 1 then
               Set_Idle (T);
            end if;
         end;
      end if;

      Pin_Count := Pin_Count - 1;
      return Last;
   end Unpin;

end System.Optional_Pins;
