------------------------------------------------------------------------------
--                                                                          --
--                         GNAT COMPILER COMPONENTS                         --
--                                                                          --
--                     O P T I O N A L _ O B J E C T S                      --
--                                                                          --
--                                 S p e c                                  --
--                                                                          --
--          Copyright (C) 2026, Free Software Foundation, Inc.              --
--                                                                          --
-- GNAT is free software;  you can  redistribute it  and/or modify it under --
-- terms of the  GNU General Public License as published  by the Free Soft- --
-- ware  Foundation;  either version 3,  or (at your option) any later ver- --
-- sion.  GNAT is distributed in the hope that it will be useful, but WITH- --
-- OUT ANY WARRANTY;  without even the  implied warranty of MERCHANTABILITY --
-- or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License --
-- for  more details.  You should have  received  a copy of the GNU General --
-- Public License  distributed with GNAT; see file COPYING3.  If not, go to --
-- http://www.gnu.org/licenses for a complete copy of the license.          --
--                                                                          --
-- GNAT was originally developed  by the GNAT team at  New York University. --
-- Extensive contributions were provided by Ada Core Technologies Inc.      --
--                                                                          --
------------------------------------------------------------------------------

--  Semantic and expansion routines for optional objects (GNAT extension,
--  AI22-0152-1), i.e. for subtype indications preceded by a null inclusion:

--    type Tree is record
--       Data        : Integer;
--       Left, Right : null or Tree;
--    end record;

--  For a record or array type T, "null or T" denotes an internally generated
--  record type, the optional wrapper of T, which owns a heap copy of a value
--  of T or is null:

--    type TNIR is access T;              --  Is_Optional_Wrapper_Access
--    type TNI is record                  --  Is_Optional_Wrapper
--       _p : TNIR;
--    end record;
--    procedure TNIA (V : in out TNI);    --  Adjust: deep copy
--    procedure TNIF (V : in out TNI);    --  Finalize: release

--  The wrapper is a controlled type (with strict finalization), so the
--  existing finalization machinery deals with objects and components of
--  wrapper types (deep adjustment and finalization of enclosing records and
--  arrays, scope exit, exception propagation). Its Adjust and Finalize
--  procedures are found through the entity fields Optional_Wrapper_Adjust
--  and Optional_Wrapper_Finalize (see Exp_Util.Find_Controlled_Prim_Op).

--  The type, its access type and the two subprogram declarations are inserted
--  before the declaration that contains the first null inclusion of T (for
--  a component, before the enclosing type declaration). One wrapper is
--  generated per type T and cached in the Optional_Wrapper field of T; it is
--  reused as long as its scope is active. The bodies of the two procedures
--  need T to be frozen: they are inserted immediately if T is already
--  frozen, otherwise they are appended to the freeze actions of T (see
--  Exp_Ch3.Freeze_Type). A component of the record type being declared
--  ("Left : null or Tree" inside Tree) is processed before the components
--  are analyzed, and the access type then designates an incomplete view of
--  the record type (see Sem_Ch3.Check_Anonymous_Access_Component). The
--  wrapper of an incomplete type is also recorded on its full view when the
--  type is completed, and the full view is checked then.

--  Only untagged, nonlimited record and array types declared in the current
--  compilation unit are supported for now, without constraint, outside of
--  generic units.

with Types; use Types;

package Optional_Objects is

   procedure Build_Pending_Wrapper_Bodies (Typ : Entity_Id);
   --  Called when type Typ is frozen, after its own type support subprograms
   --  have been built. If Typ has an optional wrapper whose Adjust and
   --  Finalize bodies have not been built yet, append them to the freeze
   --  actions of Typ.

   procedure Check_Optional_Completion (Inc_T : Entity_Id; N : Node_Id);
   --  Called when the incomplete type Inc_T, which has an optional wrapper, is
   --  completed by declaration N. Reject the completion if it is a private
   --  type or extension, a task type or a protected type. Full type
   --  declarations are checked by Complete_Optional_Wrapper.

   procedure Complete_Optional_Wrapper (Full_T : Entity_Id; Inc_T : Entity_Id);
   --  Called after the analysis of the full type declaration of Full_T, if
   --  Full_T or its incomplete view Inc_T (Empty if none) has an optional
   --  wrapper. Record the wrapper of Inc_T also as the wrapper of Full_T, and
   --  check that Full_T is a type supported in null inclusions; this is where
   --  a record type with a self-referencing optional component is found to
   --  be limited because of a limited component.

   function Is_Optional_Wrapper_Reference (N : Node_Id) return Boolean;
   --  True if N is a reference to an optional wrapper type, as produced by
   --  the rewriting of a subtype indication with a null inclusion. Used to
   --  avoid processing a null inclusion twice (reanalysis, copies of trees).

   function Legal_Null_Inclusion
     (Ind      : Node_Id;
      Context  : Node_Id;
      Self_Typ : Entity_Id := Empty) return Boolean;
   --  Ind is a subtype indication preceded by "null or", Context is the
   --  declaration or component definition that contains it. Return True if a
   --  wrapper can be generated for Ind in this context, otherwise post an
   --  error on Ind and return False. If Self_Typ is present, Ind denotes the
   --  record type Self_Typ that is being declared (a self-referencing
   --  component). Otherwise the subtype mark of Ind is analyzed.

   procedure Make_Null_Inclusion
     (Ind      : Node_Id;
      Context  : Node_Id;
      Self_Typ : Entity_Id := Empty);
   --  Ind and Context are as for Legal_Null_Inclusion, which must have
   --  returned True. Find or generate the optional wrapper of the type of Ind
   --  and rewrite Ind as a reference to the wrapper. If Self_Typ is present,
   --  its incomplete view must have been declared already.

   function Optional_Access_Type (W : Entity_Id) return Entity_Id;
   --  Given an optional wrapper type W, return the access type of its
   --  component.

   function Optional_Designated_Type (W : Entity_Id) return Entity_Id;
   --  Given an optional wrapper type W, return the type designated by its
   --  component (the full view if available).

   procedure Process_Null_Inclusion (Ind : Node_Id; Context : Node_Id);
   --  Process subtype indication Ind, preceded by "null or", in Context (see
   --  Legal_Null_Inclusion): unless already done, check its legality and on
   --  success rewrite it as a reference to the optional wrapper of its type.

end Optional_Objects;
