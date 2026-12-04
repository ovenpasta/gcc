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
   --  A table, in static storage or on the heap (only a prefix of length
   --  Mask + 1 is used)

   function To_Table is new Ada.Unchecked_Conversion (Address, Table_Ptr);

   type Table_Desc is record
      Table : Address;
      --  The entries: Inline, or a heap table, or Null_Address before the
      --  first pin

      Inline : Address;
      --  The static entries of the table (Inline_Size of them)

      Inline_Log : Natural;
      --  Log2 of the number of static entries

      Mask : Index;
      --  Capacity minus 1 (0 before the first pin)

      Log : Natural;
      --  Log2 of the capacity

      Pre : Natural;
      --  Number of high bits of the hash that are not used for the index in
      --  the table (those that select the stripe in the shared mode)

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

   procedure Setup (D : Desc_Ptr);
   pragma Inline (Setup);
   --  Make D use its static entries if it is not set up yet

   procedure Find
     (D     : Desc_Ptr;
      Key   : Address;
      H     : Unsigned_64;
      Pos   : out Index;
      Found : out Boolean);
   pragma Inline (Find);
   --  Look for Key, of hash H, in D (set up). If found, set Pos to its entry
   --  and Found to True, otherwise set Pos to the free entry where Key would
   --  be inserted and Found to False.

   function Grow (D : Desc_Ptr) return Boolean;
   --  Double the capacity of D (moving it to the heap). Return False, with D
   --  unchanged, if no memory is available.

   function Add (D : Desc_Ptr; Key : Address) return Boolean;
   --  Add a pin of Key to D. Return False, with D unchanged, if a new entry
   --  is needed and D cannot grow.

   function Remove_Pin (D : Desc_Ptr; Pos : Index) return Boolean;
   --  Remove a pin of the key of the used entry at Pos of D. Return True if
   --  the key was detached and this was its last pin.

   procedure Remove (D : Desc_Ptr; Pos : Index);
   --  Remove the entry at Pos (backward-shift deletion, so that no probe
   --  sequence is broken), and give the heap table back when D is empty.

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
      return Index (Shift_Right (Shift_Left (H, D.Pre), 64 - D.Log));
   end Home;

   -----------
   -- Setup --
   -----------

   procedure Setup (D : Desc_Ptr) is
   begin
      if D.Mask = 0 then
         D.Table := D.Inline;
         D.Log   := D.Inline_Log;
         D.Mask  := 2 ** D.Inline_Log - 1;
      end if;
   end Setup;

   ----------
   -- Find --
   ----------

   procedure Find
     (D     : Desc_Ptr;
      Key   : Address;
      H     : Unsigned_64;
      Pos   : out Index;
      Found : out Boolean)
   is
      T : constant Table_Ptr := To_Table (D.Table);
      I : Index := Home (D, H);
   begin
      loop
         if T (I).Key = Key then
            Pos   := I;
            Found := True;
            return;

         elsif T (I).Key = Null_Address then
            Pos   := I;
            Found := False;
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
      New_Addr : Address;
      New_T    : Table_Ptr;
      Found    : Boolean;
      Pos      : Index;

   begin
      if D.Log + D.Pre >= 64 - 4 or else D.Log >= Max_Log then
         return False;
      end if;

      New_Addr :=
        System.CRTL.malloc
          (System.CRTL.size_t (New_Cap)
             * System.CRTL.size_t (Table_Type'Component_Size / Storage_Unit));

      if New_Addr = Null_Address then
         return False;
      end if;

      New_T := To_Table (New_Addr);

      for J in 0 .. New_Cap - 1 loop
         New_T (J) := Free_Entry;
      end loop;

      D.Table := New_Addr;
      D.Mask  := New_Cap - 1;
      D.Log   := D.Log + 1;

      for J in 0 .. Old_Mask loop
         if Old_T (J).Key /= Null_Address then
            Find (D, Old_T (J).Key, Hash (Old_T (J).Key), Pos, Found);
            New_T (Pos) := Old_T (J);
         end if;
      end loop;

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

   function Add (D : Desc_Ptr; Key : Address) return Boolean is
      H     : constant Unsigned_64 := Hash (Key);
      Found : Boolean;
      Pos   : Index;
      T     : Table_Ptr;

   begin
      Setup (D);
      Find (D, Key, H, Pos, Found);

      if Found then
         T := To_Table (D.Table);
         T (Pos).Count := T (Pos).Count + 1;

      else
         --  Keep the load factor at most 3/4

         if 4 * (D.Used + 1) > 3 * (D.Mask + 1) then
            if not Grow (D) then
               return False;
            end if;

            Find (D, Key, H, Pos, Found);
         end if;

         T := To_Table (D.Table);
         T (Pos) := (Key => Key, Count => 1, Detached => False);
         D.Used := D.Used + 1;
      end if;

      return True;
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
         System.CRTL.free (D.Table);
         D.Table := D.Inline;
         D.Log   := D.Inline_Log;
         D.Mask  := 2 ** D.Inline_Log - 1;
      end if;
   end Remove;

   ----------------
   -- Remove_Pin --
   ----------------

   function Remove_Pin (D : Desc_Ptr; Pos : Index) return Boolean is
      T        : constant Table_Ptr := To_Table (D.Table);
      Detached : Boolean;

   begin
      if T (Pos).Count > 1 then
         T (Pos).Count := T (Pos).Count - 1;
         return False;
      end if;

      Detached := T (Pos).Detached;
      Remove (D, Pos);
      return Detached;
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

   Seq_Inline_Log : constant := 4;

   type Seq_Inline_Type is
     array (Index range 0 .. 2 ** Seq_Inline_Log - 1) of Entry_Type;

   Seq_Inline : Seq_Inline_Type := (others => (Null_Address, 0, False));
   pragma Thread_Local_Storage (Seq_Inline);

   Seq : aliased Table_Desc :=
     (Table      => Null_Address,
      Inline     => Null_Address,
      Inline_Log => Seq_Inline_Log,
      Mask       => 0,
      Log        => 0,
      Pre        => 0,
      Used       => 0);
   pragma Thread_Local_Storage (Seq);
   --  The table of the task (Inline is set when the table is set up)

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

   Stripe_Bits : constant := 6;
   Stripes     : constant := 2 ** Stripe_Bits;

   Stripe_Inline_Log : constant := 3;

   type Stripe_Inline_Type is
     array (Index range 0 .. 2 ** Stripe_Inline_Log - 1) of Entry_Type;

   type Stripe_Type is record
      Lock   : aliased System.OS_Locks.RTS_Lock;
      Desc   : aliased Table_Desc;
      Inline : aliased Stripe_Inline_Type;
   end record;

   type Stripe_Array is array (0 .. Stripes - 1) of aliased Stripe_Type;
   type Stripe_Array_Ptr is access all Stripe_Array;
   for Stripe_Array_Ptr'Storage_Size use 0;
   pragma No_Strict_Aliasing (Stripe_Array_Ptr);

   function To_Stripes is
     new Ada.Unchecked_Conversion (Address, Stripe_Array_Ptr);

   Mode_Unknown    : constant := 0;
   Mode_Sequential : constant := 1;
   Mode_Shared     : constant := 2;

   Mode : Unsigned_8 := Mode_Unknown;
   --  Read with acquire semantics and written with release semantics

   Shared_Table : Address := Null_Address;
   --  The stripes (on the heap) in the shared mode, set before Mode

   Acquire : constant := 2;
   Release : constant := 3;
   Seq_Cst : constant := 5;

   function Load_8 (Ptr : Address; Model : Integer) return Unsigned_8;
   pragma Import (Intrinsic, Load_8, "__atomic_load_1");

   procedure Store_8 (Ptr : Address; Val : Unsigned_8; Model : Integer);
   pragma Import (Intrinsic, Store_8, "__atomic_store_1");

   function Add_Fetch_32
     (Ptr : Address; Val : Unsigned_32; Model : Integer) return Unsigned_32;
   pragma Import (Intrinsic, Add_Fetch_32, "__atomic_add_fetch_4");

   function Sub_Fetch_32
     (Ptr : Address; Val : Unsigned_32; Model : Integer) return Unsigned_32;
   pragma Import (Intrinsic, Sub_Fetch_32, "__atomic_sub_fetch_4");

   function Compare_Exchange
     (Ptr           : Address;
      Expected      : Address;
      Desired       : Integer_Address;
      Weak          : Boolean;
      Success_Model : Integer;
      Failure_Model : Integer) return Boolean;
   pragma Import (Intrinsic, Compare_Exchange, "__atomic_compare_exchange_n");

   function Current_Mode return Unsigned_8;
   pragma Inline (Current_Mode);
   --  The mode, chosen at the first call

   procedure Choose_Mode;
   --  Choose the mode (see the spec). In the shared mode, allocate the
   --  stripes and initialize their locks; if another task has done it
   --  concurrently, use its stripes and give ours back.

   function Stripe_Of (Key : Address) return not null access Stripe_Type;
   pragma Inline (Stripe_Of);
   --  The stripe of the shared table that holds Key

   procedure Lock (S : not null access Stripe_Type);
   procedure Unlock (S : not null access Stripe_Type);
   pragma Inline (Lock);
   pragma Inline (Unlock);
   --  Acquire and release the lock of stripe S

   procedure Note_Used (Was_Used : Index; S : not null access Stripe_Type);
   pragma Inline (Note_Used);
   --  Update Pins_In_Use after a change of the number of used entries of S
   --  (called with the lock of S held)

   -----------------
   -- Choose_Mode --
   -----------------

   procedure Choose_Mode is
      Size     : constant System.CRTL.size_t :=
                   System.CRTL.size_t (Stripe_Array'Size / Storage_Unit);
      New_Addr : Address;
      Expected : aliased Integer_Address := 0;

   begin
      if SSL."=" (SSL.Acquire_RTS_Lock, SSL.Null_Set_Address'Access) then
         Store_8 (Mode'Address, Mode_Sequential, Release);
         return;
      end if;

      if Shared_Table = Null_Address then
         New_Addr := System.CRTL.malloc (Size);

         if New_Addr = Null_Address then
            raise Storage_Error with "cannot allocate the pin table";
         end if;

         declare
            S : constant Stripe_Array_Ptr := To_Stripes (New_Addr);
         begin
            for J in S'Range loop
               SSL.Initialize_RTS_Lock (S (J).Lock'Address);
               S (J).Inline := (others => Free_Entry);
               S (J).Desc :=
                 (Table      => Null_Address,
                  Inline     => S (J).Inline'Address,
                  Inline_Log => Stripe_Inline_Log,
                  Mask       => 0,
                  Log        => 0,
                  Pre        => Stripe_Bits,
                  Used       => 0);
            end loop;

            if not Compare_Exchange
                     (Shared_Table'Address, Expected'Address,
                      To_Integer (New_Addr), False, Seq_Cst, Seq_Cst)
            then
               for J in S'Range loop
                  SSL.Finalize_RTS_Lock (S (J).Lock'Address);
               end loop;

               System.CRTL.free (New_Addr);
            end if;
         end;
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

   ----------
   -- Lock --
   ----------

   procedure Lock (S : not null access Stripe_Type) is
   begin
      SSL.Acquire_RTS_Lock (S.Lock'Address);
   end Lock;

   ---------------
   -- Note_Used --
   ---------------

   procedure Note_Used (Was_Used : Index; S : not null access Stripe_Type) is
      Ignore : Unsigned_32;
   begin
      if Was_Used = 0 and then S.Desc.Used /= 0 then
         Ignore := Add_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
      elsif Was_Used /= 0 and then S.Desc.Used = 0 then
         Ignore := Sub_Fetch_32 (Pins_In_Use'Address, 1, Seq_Cst);
      end if;
   end Note_Used;

   ---------------
   -- Stripe_Of --
   ---------------

   function Stripe_Of (Key : Address) return not null access Stripe_Type is
   begin
      return
        To_Stripes (Shared_Table)
          (Integer (Shift_Right (Hash (Key), 64 - Stripe_Bits)))'Access;
   end Stripe_Of;

   ------------
   -- Unlock --
   ------------

   procedure Unlock (S : not null access Stripe_Type) is
   begin
      SSL.Release_RTS_Lock (S.Lock'Address);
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
            Find (Seq_Desc, Block, Hash (Block), Pos, Found);
         end if;

      else
         declare
            S : constant not null access Stripe_Type := Stripe_Of (Block);
         begin
            Lock (S);

            if S.Desc.Mask /= 0 then
               Find (S.Desc'Access, Block, Hash (Block), Pos, Found);
            end if;

            Unlock (S);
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
            Find (Seq_Desc, Block, Hash (Block), Pos, Found);

            if Found then
               To_Table (Seq.Table) (Pos).Detached := True;
            end if;
         end if;

      else
         declare
            S : constant not null access Stripe_Type := Stripe_Of (Block);
         begin
            Lock (S);

            if S.Desc.Mask /= 0 then
               Find (S.Desc'Access, Block, Hash (Block), Pos, Found);

               if Found then
                  To_Table (S.Desc.Table) (Pos).Detached := True;
               end if;
            end if;

            Unlock (S);
         end;
      end if;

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
      OK : Boolean;

   begin
      if Block = Null_Address then
         return;
      end if;

      if Current_Mode = Mode_Sequential then
         if not Add (Seq_Desc, Block) then
            raise Storage_Error with "too many optional objects in use";
         end if;

         Pins_In_Use := Pins_In_Use + 1;

      else
         declare
            S        : constant not null access Stripe_Type :=
                         Stripe_Of (Block);
            Was_Used : Index;
         begin
            Lock (S);
            Was_Used := S.Desc.Used;
            OK := Add (S.Desc'Access, Block);
            Note_Used (Was_Used, S);
            Unlock (S);
         end;

         if not OK then
            raise Storage_Error with "too many optional objects in use";
         end if;
      end if;

      Pin_Count := Pin_Count + 1;
   end Pin;

   ---------------
   -- Pin_Group --
   ---------------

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

         if Group /= Small_Stack'Address then
            System.CRTL.free (Group);
         end if;

         Group      := New_Addr;
         Group_Size := 2 * Group_Size;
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
         System.CRTL.free (Group);
         Group      := Small_Stack'Address;
         Group_Size := Small_Group;
      end if;
   end Unpin_Group;

   -----------
   -- Unpin --
   -----------

   function Unpin (Block : Address) return Boolean is
      Found : Boolean := False;
      Last  : Boolean := False;
      Pos   : Index;

   begin
      if Block = Null_Address then
         return False;
      end if;

      if Current_Mode = Mode_Sequential then
         if Seq.Mask /= 0 then
            Find (Seq_Desc, Block, Hash (Block), Pos, Found);

            if Found then
               Last := Remove_Pin (Seq_Desc, Pos);
               Pins_In_Use := Pins_In_Use - 1;
            end if;
         end if;

      else
         declare
            S        : constant not null access Stripe_Type :=
                         Stripe_Of (Block);
            Was_Used : Index;
         begin
            Lock (S);
            Was_Used := S.Desc.Used;

            if S.Desc.Mask /= 0 then
               Find (S.Desc'Access, Block, Hash (Block), Pos, Found);

               if Found then
                  Last := Remove_Pin (S.Desc'Access, Pos);
                  Note_Used (Was_Used, S);
               end if;
            end if;

            Unlock (S);
         end;
      end if;

      if Found then
         Pin_Count := Pin_Count - 1;
      end if;

      return Last;
   end Unpin;

end System.Optional_Pins;
