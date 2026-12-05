------------------------------------------------------------------------------
--                                                                          --
--                         GNAT RUN-TIME COMPONENTS                         --
--                                                                          --
--                  S Y S T E M . O P T I O N A L _ P I N S                 --
--                                                                          --
--                                 S p e c                                  --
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

--  Interference check of optional objects (GNAT extension, AI22-0152-1).

--  The value of an optional object is held in a heap block that the object
--  owns. While a reference into a block is live (a by-reference actual, a
--  loop over a part of the value, the address of a part held by an
--  expression while a call runs), the compiled code "pins" the block, and
--  unpins it when the reference dies (normally, by exception or by abort).
--  Releasing or replacing a pinned block raises Program_Error.

--  The pins are kept in a side table keyed by the address of the block: the
--  representation of optional objects does not depend on the check, and
--  units compiled with and without the check can be mixed. The table is an
--  open-addressing hash table with linear probing and backward-shift
--  deletion; Pin, Unpin and the lookups are O(1) expected.

--  There are two modes:

--  * Sequential, from the first operation of the program when the tasking
--    run time is not part of the program (it installs its soft links from
--    a linker constructor, before any Ada code runs, and tells this unit,
--    which then chooses the shared mode at once), as long as a single
--    thread (normally the environment task) uses optional objects:
--    one table, held in a static array while it has at most 48 entries
--    and on the heap beyond (doubling when three quarters full, returned
--    when the last pin is removed). No lock: the thread that made the first
--    operation owns the table, and marks it busy (an atomic flag) during
--    each operation.

--  * Shared, from the first operation made by another thread (a task, or a
--    foreign thread created by C code, with or without the tasking run
--    time, which may have been loaded with a shared library since): that
--    thread switches the mode, which moves the pins of the owner of the
--    sequential table to a table of the shared mode (after the owner has
--    finished the operation it may be in, and before it starts another
--    one). Then the pins of every task are seen by every task (a task may
--    release an object while another task holds a reference into it, after
--    a rendezvous, a protected action, the end of a task, a suspension
--    object, a mutex of C code...). Each task that holds pins owns a table
--    (with 48 static entries) on the heap, registered in a list: the task
--    changes only its own table (under the lock of the table, a POSIX
--    mutex, which the other tasks take only to look up a block), so the
--    pins of different tasks do not contend; a release check looks up the
--    block in the tables of all the tasks that may hold it (each table has
--    a summary of its entries per bucket of hash values, readable without
--    the lock). A task keeps its table after its last pin (idle), so that
--    a task that pins and unpins repeatedly writes no shared location;
--    idle tables are taken back by the release checks of the tasks, or
--    reused by other tasks (so the tables are about as many as the tasks
--    that hold pins at the same time). The critical sections take no other
--    lock (except the global lock of detached blocks, taken first), call no
--    user code and raise no exception, so the operations may be used in
--    protected actions.

--  Neither the choice nor the switch raises Program_Error: threads that use
--  optional objects with proper synchronization get no exception from
--  them (review 8: the former rule that only the thread that chose the
--  sequential mode may use pins rejected such programs).

--  The pins of one task on one block are counted with those of the other
--  tasks on the same block: a block detached by a task (see Detach) is
--  finalized and freed by the task that removes its last pin.

--  None of the operations is an abort completion point: with the GCC
--  zero-cost exception mechanism (ZCX), an abort is only delivered at
--  polling points, so a table is never left in an inconsistent state, and
--  a lock is never left held. (This depends on ZCX: with the setjmp/longjmp
--  mechanism, an asynchronous abort could interrupt a critical section,
--  and the operations would have to defer abort.) A stack overflow
--  (Storage_Error) is detected before a lock is taken, and leaves no table
--  in an inconsistent state: Pin
--  probes the stack deep enough for itself and for the Unpin of the pin,
--  so Unpin never fails (see Stack use in the body).

package System.Optional_Pins is
   pragma Preelaborate;

   Pins_In_Use : Natural := 0;
   pragma Atomic (Pins_In_Use);
   --  Zero if no block is pinned in the program. The compiled code reads it
   --  before calling Check_Release or Detach: when it is 0, a release needs
   --  no other check. In the sequential mode, this is the number of pins;
   --  in the shared mode, the number of tables owned by tasks (it is
   --  incremented before the first pin of a task that has no table, and
   --  decremented when a table that has been idle since its last unpin is
   --  taken back, see the body, so a task that has synchronized with a task
   --  that holds a pin sees a nonzero value; it may be nonzero when no pin
   --  is held, which only costs a call to Check_Release or Detach).

   Pin_Count : Natural := 0;
   pragma Thread_Local_Storage (Pin_Count);
   --  Number of pins held by the current task (for diagnostics and tests)

   procedure Pin (Block : Address);
   --  Add a pin on the block at address Block. Nothing is done if Block is
   --  Null_Address. If the table cannot grow, Storage_Error is raised and
   --  no pin is added.

   function Unpin (Block : Address) return Boolean;
   --  Remove a pin of the block at address Block (added by Pin). Return True
   --  if the block has been detached (see Detach) and this was its last pin:
   --  the caller must then finalize and free it. Nothing is done and False is
   --  returned if Block is Null_Address.

   procedure Check_Release (Block : Address);
   --  Raise Program_Error ("optional object is in use") if the block at
   --  address Block is pinned (by any task in the shared mode). Called before
   --  an explicit release or replacement of the value of an optional object,
   --  before anything is changed.

   function Detach (Block : Address) return Boolean;
   --  Called for an implicit release of the block at address Block (the
   --  finalization of its owner). If the block is pinned, mark it as
   --  detached and return True: the caller sets its owner to null and raises
   --  Program_Error (see Raise_In_Use), and the block is finalized and freed
   --  when its last pin is removed. Otherwise return False.

   function Group_Mark return Natural;
   --  Return the current position in the group stack of the task (see
   --  Pin_Group)

   procedure Pin_Group (Block : Address);
   --  Pin the block at address Block (nothing if Null_Address) and record
   --  it on the group stack of the task, so that it is unpinned by Unpin_
   --  Group. Used when the number of blocks to pin is not known statically
   --  (the blocks owned by an array of records with optional components).
   --  If the group stack or the table cannot grow, Storage_Error is raised
   --  and nothing is pinned or recorded.

   procedure Unpin_Group (Mark : Natural);
   --  Unpin the blocks recorded on the group stack after position Mark (a
   --  value returned by Group_Mark) and pop them. A block that was detached
   --  and whose last pin is removed is not released (it leaks): this only
   --  happens after an implicit release of a pinned block, which raised
   --  Program_Error.

   procedure Raise_In_Use;
   pragma No_Return (Raise_In_Use);
   --  Raise Program_Error with the message "optional object is in use"

end System.Optional_Pins;
