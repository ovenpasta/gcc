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
with System.Soft_Links;
with System.Storage_Elements; use System.Storage_Elements;

package body System.Optional_Pins is

   package SSL renames System.Soft_Links;

   use type System.CRTL.size_t;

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
   --  Remove a pin of the key of the used entry at Pos of D. Removed is set
   --  if this was the last pin of the key (its entry is then removed).

   procedure Remove (D : Desc_Ptr; Pos : Index);
   --  Remove the entry at Pos (backward-shift deletion, so that no probe
   --  sequence is broken), and give the heap table back when D is empty.

   procedure Probe_Stack;
   pragma No_Inline (Probe_Stack);
   --  Touch the stack below the frame of the caller, deeper than any of the
   --  operations below goes (including malloc and free, and the RTS locks),
   --  so that a stack overflow raises Storage_Error before a lock is taken,
   --  never while it is held (called first by each operation of the shared
   --  mode). The changes of a table are ordered so that it is consistent
   --  at each call (only malloc and free are called, before and after the
   --  change), so a stack overflow there leaves no inconsistent state.

   -----------------
   -- Probe_Stack --
   -----------------

   procedure Probe_Stack is
      Page : constant := 4096;
      Area : array (1 .. 4 * Page) of Character;
      pragma Volatile (Area);
   begin
      for J in 0 .. 3 loop
         Area (1 + J * Page) := ' ';
      end loop;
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

   --  The table of the task (of the program) in thread-local storage

   Seq_Inline : Inline_Entries := (others => (Null_Address, 0, False));
   pragma Thread_Local_Storage (Seq_Inline);

   Seq : aliased Table_Desc :=
     (Table  => Null_Address,
      Inline => Null_Address,
      Mask   => 0,
      Log    => 0,
      Used   => 0);
   pragma Thread_Local_Storage (Seq);
   --  Inline is set when the table is first used (the address of a variable
   --  in thread-local storage is not static)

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
   --  other tasks to read it. For each of 256 buckets of hash values, it
   --  also has the number of blocks of the bucket that it holds, written
   --  by the owner (under the lock, with release semantics) and read by the
   --  other tasks without the lock (with acquire semantics): a task that
   --  finds 0 for the bucket of a block need not lock the table. If a pin
   --  happened before a check (the two tasks synchronized in between), the
   --  check sees a nonzero count and then finds the entry under the lock.

   --  A task owns a table while it holds pins: it claims one (preferably
   --  the one it used last) when it takes its first pin, and gives it back
   --  when it removes its last one, so the tables of terminated tasks are
   --  reused and their number is that of the tasks that hold pins at the
   --  same time. Tables are never freed (other tasks may be walking the
   --  list).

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

   type Bucket_Counts is array (0 .. 2 ** Bucket_Bits - 1) of Unsigned_32;

   type Task_Table is record
      Lock : aliased System.OS_Locks.RTS_Lock;
      --  Protects Desc and the entries

      Desc : aliased Table_Desc;
      --  The table

      Owner : Unsigned_32;
      --  1 while a task owns the table, 0 when it is free (atomic)

      Next : Address;
      --  The next table of the list (set before the table is published)

      Counts : Bucket_Counts;
      --  Number of entries of each bucket (written under the lock, read
      --  without it, atomically)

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

   Mode : Unsigned_8 := Mode_Unknown;
   --  Read with acquire semantics and written with release semantics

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

   function Current_Mode return Unsigned_8;
   pragma Inline (Current_Mode);
   --  The mode, chosen at the first call

   procedure Choose_Mode;
   --  Choose the mode (see the spec). In the shared mode, allocate the
   --  global area and initialize its lock; if another task has done it
   --  concurrently, use its area and give ours back.

   function Bucket (Key : Address) return Natural;
   pragma Inline (Bucket);
   --  The bucket of Key

   function First_Table return Task_Table_Ptr;
   pragma Inline (First_Table);
   --  The first table of the list (null if none)

   function Claim return Task_Table_Ptr;
   --  Claim a table for the task, which holds no pin: the one it owned last
   --  if it is free, otherwise another free one, otherwise a new one. Raise
   --  Storage_Error if a new table cannot be allocated.

   procedure Give_Back (T : Task_Table_Ptr);
   pragma Inline (Give_Back);
   --  Make T, which has no entry, free (the task removed its last pin)

   procedure Lock (T : Task_Table_Ptr);
   procedure Unlock (T : Task_Table_Ptr);
   pragma Inline (Lock);
   pragma Inline (Unlock);
   --  Acquire and release the lock of table T

   procedure Note_Entry (T : Task_Table_Ptr; Key : Address; Added : Boolean);
   pragma Inline (Note_Entry);
   --  Update the count of the bucket of Key in T after the addition (Added)
   --  or the removal of an entry for Key (called with the lock of T held)

   function May_Hold (T : Task_Table_Ptr; B : Natural) return Boolean;
   pragma Inline (May_Hold);
   --  False if T holds no entry of bucket B (as far as the current task can
   --  know: see above)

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
   -- Choose_Mode --
   -----------------

   procedure Choose_Mode is
      Size     : constant System.CRTL.size_t :=
                   System.CRTL.size_t (Global_Area'Size / Storage_Unit);
      New_Addr : Address;
      Expected : aliased Integer_Address := 0;

   begin
      if SSL."=" (SSL.Acquire_RTS_Lock, SSL.Null_Set_Address'Access) then
         Store_8 (Mode'Address, Mode_Sequential, Release);
         return;
      end if;

      if Load_Address (Global'Address, Acquire) = 0 then
         New_Addr := System.CRTL.malloc (Size);

         if New_Addr = Null_Address then
            raise Storage_Error with "cannot allocate the pin table";
         end if;

         SSL.Initialize_RTS_Lock (To_Global (New_Addr).Detach_Lock'Address);

         if not Compare_Exchange_Address
                  (Global'Address, Expected'Address, To_Integer (New_Addr),
                   False, Seq_Cst, Seq_Cst)
         then
            SSL.Finalize_RTS_Lock (To_Global (New_Addr).Detach_Lock'Address);
            System.CRTL.free (New_Addr);
         end if;
      end if;

      Store_8 (Mode'Address, Mode_Shared, Release);
   end Choose_Mode;

   ------------------
   -- Current_Mode --
   ------------------

   function Current_Mode return Unsigned_8 is
      M : Unsigned_8 := Load_8 (Mode'Address, Acquire);
   begin
      if M = Mode_Unknown then
         Choose_Mode;
         M := Load_8 (Mode'Address, Acquire);
      end if;

      return M;
   end Current_Mode;

   -----------
   -- Claim --
   -----------

   function Claim return Task_Table_Ptr is
      Size     : constant System.CRTL.size_t :=
                   System.CRTL.size_t (Task_Table'Size / Storage_Unit) + 64;
      Zero     : aliased Unsigned_32;
      Expected : aliased Integer_Address;
      New_Addr : Address;
      T        : Task_Table_Ptr;
      Ignore   : Unsigned_32;

   begin
      --  The table owned last, if it is still free

      if Mine /= Null_Address then
         T    := To_Task_Table (Mine);
         Zero := 0;

         if Compare_Exchange_32
              (T.Owner'Address, Zero'Address, 1, False, Acquire, Acquire)
         then
            Ignore := Add_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
            return T;
         end if;
      end if;

      --  Another free table

      T := First_Table;
      while T /= null loop
         Zero := 0;

         if Load_32 (T.Owner'Address, Acquire) = 0
           and then Compare_Exchange_32
                      (T.Owner'Address, Zero'Address, 1, False,
                       Acquire, Acquire)
         then
            Mine   := T.all'Address;
            Ignore := Add_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
            return T;
         end if;

         T := To_Task_Table (T.Next);
      end loop;

      --  A new table, owned, added at the head of the list (followed by a
      --  cache line of padding, so that the lines it shares with other
      --  tables, written by other tasks, are as few as possible)

      New_Addr := System.CRTL.malloc (Size);

      if New_Addr = Null_Address then
         raise Storage_Error with "cannot allocate a pin table";
      end if;

      T := To_Task_Table (New_Addr);
      SSL.Initialize_RTS_Lock (T.Lock'Address);
      T.Inline := (others => Free_Entry);
      T.Desc   :=
        (Table  => Null_Address,
         Inline => T.Inline'Address,
         Mask   => 0,
         Log    => 0,
         Used   => 0);
      T.Owner  := 1;
      T.Counts := (others => 0);

      loop
         Expected := Load_Address (Tables'Address, Acquire);
         T.Next   := To_Address (Expected);

         exit when Compare_Exchange_Address
                     (Tables'Address, Expected'Address,
                      To_Integer (T.all'Address), False, Seq_Cst, Seq_Cst);
      end loop;

      Mine   := T.all'Address;
      Ignore := Add_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
      return T;
   end Claim;

   -----------------
   -- First_Table --
   -----------------

   function First_Table return Task_Table_Ptr is
   begin
      return
        To_Task_Table (To_Address (Load_Address (Tables'Address, Acquire)));
   end First_Table;

   ---------------
   -- Give_Back --
   ---------------

   procedure Give_Back (T : Task_Table_Ptr) is
      Ignore : Unsigned_32;
   begin
      Ignore := Sub_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
      Store_32 (T.Owner'Address, 0, Release);
   end Give_Back;

   ----------
   -- Lock --
   ----------

   procedure Lock (T : Task_Table_Ptr) is
   begin
      SSL.Acquire_RTS_Lock (T.Lock'Address);
   end Lock;

   --------------
   -- May_Hold --
   --------------

   function May_Hold (T : Task_Table_Ptr; B : Natural) return Boolean is
   begin
      return Load_32 (T.Counts (B)'Address, Acquire) /= 0;
   end May_Hold;

   ----------------
   -- Note_Entry --
   ----------------

   procedure Note_Entry (T : Task_Table_Ptr; Key : Address; Added : Boolean)
   is
      B : constant Natural := Bucket (Key);
   begin
      if Added then
         Store_32 (T.Counts (B)'Address, T.Counts (B) + 1, Release);
      else
         Store_32 (T.Counts (B)'Address, T.Counts (B) - 1, Release);
      end if;
   end Note_Entry;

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
      SSL.Release_RTS_Lock (T.Lock'Address);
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

      if Current_Mode = Mode_Sequential then
         if Seq.Mask /= 0 then
            Find (Seq_Desc, Block, Pos, Found);
         end if;

      else
         declare
            B : constant Natural := Bucket (Block);
            T : Task_Table_Ptr   := First_Table;
         begin
            Probe_Stack;

            while T /= null loop
               if May_Hold (T, B) and then Pinned_In (T, Block) then
                  Found := True;
                  exit;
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

      if Current_Mode = Mode_Sequential then
         if Seq.Mask /= 0 then
            Find (Seq_Desc, Block, Pos, Found);

            if Found then
               To_Table (Seq.Table) (Pos).Detached := True;
            end if;
         end if;

         return Found;
      end if;

      declare
         B      : constant Natural := Bucket (Block);
         DL     : constant Address :=
                    To_Global (Global).Detach_Lock'Address;
         T      : Task_Table_Ptr := First_Table;
         Any    : Boolean := False;
         Here   : Boolean;

      begin
         Probe_Stack;

         --  Nothing to do (and no global lock to take) unless a table may
         --  hold the block

         while T /= null loop
            if May_Hold (T, B) then
               Any := True;
               exit;
            end if;

            T := To_Task_Table (T.Next);
         end loop;

         if not Any then
            return False;
         end if;

         SSL.Acquire_RTS_Lock (DL);

         T := First_Table;
         while T /= null loop
            if May_Hold (T, B) then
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

         SSL.Release_RTS_Lock (DL);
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
      OK        : Boolean;
      New_Entry : Boolean;

   begin
      if Block = Null_Address then
         return;
      end if;

      if Current_Mode = Mode_Sequential then
         Add (Seq_Desc, Block, OK, New_Entry);

         if not OK then
            raise Storage_Error with "too many optional objects in use";
         end if;

         Pins_In_Use := Pins_In_Use + 1;

      else
         declare
            T : Task_Table_Ptr;
         begin
            Probe_Stack;

            if Pin_Count = 0 then
               T := Claim;
            else
               T := To_Task_Table (Mine);
            end if;

            Lock (T);
            Add (T.Desc'Access, Block, OK, New_Entry);

            if OK and then New_Entry then
               Note_Entry (T, Block, Added => True);
            end if;

            Unlock (T);

            if not OK then
               if Pin_Count = 0 then
                  Give_Back (T);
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

      if Current_Mode = Mode_Sequential then
         declare
            D : constant Desc_Ptr := Seq_Desc;
         begin
            Find (D, Block, Pos, Found);

            if not Found then
               return False;
            end if;

            Detached := To_Table (D.Table) (Pos).Detached;
            Remove_Pin (D, Pos, Removed);
            Last := Detached and then Removed;
            Pins_In_Use := Pins_In_Use - 1;
         end;

      else
         declare
            T : constant Task_Table_Ptr := To_Task_Table (Mine);
         begin
            Probe_Stack;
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
                  SSL.Acquire_RTS_Lock (DL);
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
                          and then May_Hold (U, B)
                          and then Pinned_In (U, Block)
                        then
                           Last := False;
                           exit;
                        end if;

                        U := To_Task_Table (U.Next);
                     end loop;
                  end if;

                  SSL.Release_RTS_Lock (DL);
               end;
            end if;

            if Pin_Count = 1 then
               Give_Back (T);
            end if;
         end;
      end if;

      Pin_Count := Pin_Count - 1;
      return Last;
   end Unpin;

end System.Optional_Pins;
