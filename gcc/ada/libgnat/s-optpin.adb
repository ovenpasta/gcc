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
with System.CRTL;
with System.Storage_Elements; use System.Storage_Elements;

package body System.Optional_Pins is

   type Entry_Type is record
      Key      : Address;
      --  Address of the block, Null_Address for a free entry

      Count    : Natural;
      --  Number of pins of the block (positive for a used entry)

      Detached : Boolean;
      --  Set by Detach
   end record;

   type Index is mod 2 ** 32;
   --  Index of an entry in the table (the capacity is a power of 2, an index
   --  is reduced with Mask)

   type Table_Type is array (Index range 0 .. 2 ** 27 - 1) of Entry_Type;
   type Table_Ptr is access all Table_Type;
   for Table_Ptr'Storage_Size use 0;
   pragma No_Strict_Aliasing (Table_Ptr);
   --  The table, in Small or on the heap (only a prefix of length Mask + 1
   --  is used).

   function To_Table is new Ada.Unchecked_Conversion (Address, Table_Ptr);

   Small_Size : constant := 16;
   --  Capacity of the table held in thread-local storage

   type Small_Table is array (Index range 0 .. Small_Size - 1) of Entry_Type;

   Small : Small_Table := (others => (Null_Address, 0, False));
   pragma Thread_Local_Storage (Small);

   Table : Address := Null_Address;
   pragma Thread_Local_Storage (Table);
   --  Address of the table: Small'Address, or a heap table, or Null_Address
   --  before the first pin of the task.

   Mask : Index := 0;
   pragma Thread_Local_Storage (Mask);
   --  Capacity of the table minus 1 (0 before the first pin)

   Used : Index := 0;
   pragma Thread_Local_Storage (Used);
   --  Number of used entries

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

   -----------------------
   -- Local Subprograms --
   -----------------------

   procedure Find (Key : Address; Pos : out Index; Found : out Boolean);
   pragma Inline (Find);
   --  Look for Key in the table. If found, set Pos to its entry and Found to
   --  True, otherwise set Pos to the free entry where Key would be inserted
   --  and Found to False. The table must have been set up (Mask /= 0).

   procedure Grow;
   --  Double the capacity of the table (moving it to the heap)

   function Hash (Key : Address) return Index;
   pragma Inline (Hash);
   --  Return the preferred index of Key (before reduction by Mask)

   procedure Remove (Pos : Index);
   --  Remove the entry at Pos (backward-shift deletion, so that no probe
   --  sequence is broken), and give the heap table back when the table is
   --  empty.

   -------------------
   -- Check_Release --
   -------------------

   procedure Check_Release (Block : Address) is
      Found : Boolean;
      Pos   : Index;
   begin
      if Block /= Null_Address and then Mask /= 0 then
         Find (Block, Pos, Found);

         if Found then
            Raise_In_Use;
         end if;
      end if;
   end Check_Release;

   ------------
   -- Detach --
   ------------

   function Detach (Block : Address) return Boolean is
      Found : Boolean;
      Pos   : Index;
   begin
      if Block = Null_Address or else Mask = 0 then
         return False;
      end if;

      Find (Block, Pos, Found);

      if Found then
         To_Table (Table) (Pos).Detached := True;
      end if;

      return Found;
   end Detach;

   ----------
   -- Find --
   ----------

   procedure Find (Key : Address; Pos : out Index; Found : out Boolean) is
      T : constant Table_Ptr := To_Table (Table);
      I : Index := Hash (Key) and Mask;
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

         I := (I + 1) and Mask;
      end loop;
   end Find;

   ----------
   -- Grow --
   ----------

   procedure Grow is
      use type System.CRTL.size_t;

      Old_T    : constant Table_Ptr := To_Table (Table);
      Old_Mask : constant Index     := Mask;
      New_Cap  : constant Index     := 2 * (Old_Mask + 1);
      New_Addr : Address;
      New_T    : Table_Ptr;
      Found    : Boolean;
      Pos      : Index;

   begin
      if New_Cap > Table_Type'Length then
         raise Storage_Error with "too many optional objects in use";
      end if;

      New_Addr :=
        System.CRTL.malloc
          (System.CRTL.size_t (New_Cap)
             * System.CRTL.size_t (Table_Type'Component_Size / Storage_Unit));

      if New_Addr = Null_Address then
         raise Storage_Error;
      end if;

      New_T := To_Table (New_Addr);

      for J in 0 .. New_Cap - 1 loop
         New_T (J) := (Null_Address, 0, False);
      end loop;

      Table := New_Addr;
      Mask  := New_Cap - 1;

      for J in 0 .. Old_Mask loop
         if Old_T (J).Key /= Null_Address then
            Find (Old_T (J).Key, Pos, Found);
            New_T (Pos) := Old_T (J);
         end if;
      end loop;

      if Old_T.all'Address /= Small'Address then
         System.CRTL.free (Old_T.all'Address);
      else
         for J in Small'Range loop
            Small (J) := (Null_Address, 0, False);
         end loop;
      end if;
   end Grow;

   ----------
   -- Hash --
   ----------

   function Hash (Key : Address) return Index is
   begin
      --  Fibonacci hashing of the address without its alignment bits (heap
      --  blocks are aligned on 16 bytes), keeping the high bits.

      return
        Index ((To_Integer (Key) / 16 * 16#9E37_79B9_7F4A_7C15#)
                 / 2 ** (Integer_Address'Size - 32));
   end Hash;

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
      Found : Boolean;
      Pos   : Index;
      T     : Table_Ptr;

   begin
      if Block = Null_Address then
         return;
      end if;

      if Mask = 0 then
         Table := Small'Address;
         Mask  := Small_Size - 1;
      end if;

      Find (Block, Pos, Found);
      T := To_Table (Table);

      if Found then
         T (Pos).Count := T (Pos).Count + 1;

      else
         --  Keep the load factor at most 3/4

         if 4 * (Used + 1) > 3 * (Mask + 1) then
            Grow;
            Find (Block, Pos, Found);
            T := To_Table (Table);
         end if;

         T (Pos) := (Key => Block, Count => 1, Detached => False);
         Used := Used + 1;
      end if;

      Pin_Count := Pin_Count + 1;
   end Pin;

   ---------------
   -- Pin_Group --
   ---------------

   procedure Pin_Group (Block : Address) is
      use type System.CRTL.size_t;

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

   ------------
   -- Remove --
   ------------

   procedure Remove (Pos : Index) is
      T    : constant Table_Ptr := To_Table (Table);
      Hole : Index := Pos;
      J    : Index := Pos;
      Home : Index;

   begin
      loop
         J := (J + 1) and Mask;
         exit when T (J).Key = Null_Address;

         --  The entry at J can fill the hole unless its preferred position
         --  lies cyclically in (Hole, J].

         Home := Hash (T (J).Key) and Mask;

         if ((J - Home) and Mask) >= ((J - Hole) and Mask) then
            T (Hole) := T (J);
            Hole := J;
         end if;
      end loop;

      T (Hole) := (Null_Address, 0, False);
      Used := Used - 1;

      --  Give the heap table back when the last entry is removed

      if Used = 0 and then Table /= Small'Address then
         System.CRTL.free (Table);
         Table := Small'Address;
         Mask  := Small_Size - 1;
      end if;
   end Remove;

   -----------
   -- Unpin --
   -----------

   --  See below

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

   function Unpin (Block : Address) return Boolean is
      Found    : Boolean;
      Pos      : Index;
      T        : Table_Ptr;
      Detached : Boolean;

   begin
      if Block = Null_Address or else Mask = 0 then
         return False;
      end if;

      Find (Block, Pos, Found);

      if not Found then
         return False;
      end if;

      T := To_Table (Table);
      Pin_Count := Pin_Count - 1;

      if T (Pos).Count > 1 then
         T (Pos).Count := T (Pos).Count - 1;
         return False;
      end if;

      Detached := T (Pos).Detached;
      Remove (Pos);
      return Detached;
   end Unpin;

end System.Optional_Pins;
