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
--    function TNIE (L, R : TNI) return Boolean;  --  equality (see below)

--  The wrapper is a controlled type (with strict finalization), so the
--  existing finalization machinery deals with objects and components of
--  wrapper types (deep adjustment and finalization of enclosing records and
--  arrays, scope exit, exception propagation). Its Adjust and Finalize
--  procedures are found through the entity fields Optional_Wrapper_Adjust
--  and Optional_Wrapper_Finalize (see Exp_Util.Find_Controlled_Prim_Op).

--  The type, its access type and the three subprogram declarations are
--  inserted before the declaration that contains the first null inclusion of
--  T (for a component, before the enclosing type declaration; for a profile,
--  before the subprogram, entry, protected or task unit or access type; see
--  Insertion_Point in the body). One wrapper is generated per type T and
--  cached in the Optional_Wrapper field of T; it is reused as long as its
--  scope is active. The bodies of the three subprograms need T to be
--  frozen: they are inserted immediately if T is already frozen, otherwise
--  they are appended to the freeze actions of T (see Exp_Ch3.Freeze_Type).
--  A component of the record type being declared ("Left : null or Tree"
--  inside Tree) is processed before the components are analyzed, and the
--  access type then designates an incomplete view of the record type (see
--  Sem_Ch3.Check_Anonymous_Access_Component). The wrapper of an incomplete
--  type is also recorded on its full view when the type is completed, and
--  the full view is checked then.

--  Only untagged, nonlimited record and array types declared in the current
--  compilation unit are supported for now, without constraint, outside of
--  generic units.

--  The wrapper also has an equality function (field Optional_Wrapper_
--  Equality), which is used for its predefined equality and for the
--  equality of enclosing types:

--    function TNIE (L, R : TNI) return Boolean;
--    --  True if both are null, False if one of them is null, otherwise the
--    --  equality of a component of type T applied to L._p.all and R._p.all

--  Values of wrapper types are written in terms of T (see Sem_Res and
--  Sem_Ch4, which call the routines below):

--    null, where a wrapper is expected     (_p => null), or left as is as
--                                          the operand of "=" or "/=" or
--                                          the right side of an assignment
--    X.C, X (I), X (A .. B), X'First...    X._p.all.C, X._p.all (I), ...
--                                          (with an access check)
--    a T value V where W is expected       (_p => new T'(V))
--    (an aggregate expected as W is an aggregate of T, so this applies)
--    a W value X where T is expected       X._p.all (with an access check)

--  The two conversions of whole values are only applied when resolution
--  has otherwise failed (see Sem_Res.Resolve), so that the resolution of
--  programs that do not use null inclusions is not affected. Assignments to
--  objects of a wrapper type are expanded specifically (see Expand_Optional_
--  Assignment): the standard protocol for controlled types (finalize the
--  target, copy, adjust) would read freed memory in X := X.Left.

with Namet; use Namet;
with Types; use Types;

package Optional_Objects is

   procedure Build_Pending_Wrapper_Bodies (Typ : Entity_Id);
   --  Called when type Typ is frozen, after its own type support subprograms
   --  have been built. If Typ has an optional wrapper whose Adjust and
   --  Finalize bodies have not been built yet, append them to the freeze
   --  actions of Typ.

   procedure Check_Optional_Conformance (Designator : Entity_Id);
   --  Called when no declaration has been found for the body of subprogram
   --  Designator. If a declaration of the same scope without completion
   --  differs from it only by null inclusions in its profile, report that
   --  they do not conform (the optional wrapper being a distinct type, the
   --  body would otherwise silently declare another subprogram).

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

   procedure Expand_Optional_Assignment (N : Node_Id);
   --  Expand assignment statement N, whose target is of an optional wrapper
   --  type W and which is not an initialization (the flags No_Ctrl_Actions
   --  and No_Finalize_Actions are not set; for an initialization, only the
   --  null literal is expanded here). The new value is built before the old
   --  value of the target is released:

   --    Lhs := null                 TNIF (Lhs)
   --    Lhs := <temporary>          Old : constant TNIR := Lhs._p;
   --                                Lhs._p := Tmp._p;  Tmp._p := Old;
   --                                (Tmp is finalized by the transient scope)
   --    Lhs := Rhs                  if Lhs'Address /= Rhs'Address then
   --                                   declare
   --                                      New : W := Rhs;  --  deep copy
   --                                      Old : constant TNIR := Lhs._p;
   --                                   begin
   --                                      Lhs._p := New._p;  New._p := Old;
   --                                   end;  --  New is finalized
   --                                end if;

   --  The second form applies when the right-hand side is the result object
   --  of a function call, or a temporary built for an aggregate (which is
   --  the case of the implicit allocation (_p => new T'(V))), declared for
   --  the statement: the new value is moved, not copied.

   procedure Expand_Optional_Equality (N : Node_Id);
   --  Expand node N, an equality operator whose operands are of an optional
   --  wrapper type, possibly with one null operand.

   function Is_Optional_Aggregate (N : Node_Id) return Boolean;
   --  True if N is an aggregate of an optional wrapper type built by the
   --  compiler, i.e. (_p => <expression>).

   function Is_Optional_Dereference (N : Node_Id) return Boolean;
   --  True if N is the dereference P._p.all of the value designated by P, an
   --  expression of an optional wrapper type.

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

   function Make_Optional_Equality_Call
     (W   : Entity_Id;
      Lhs : Node_Id;
      Rhs : Node_Id) return Node_Id;
   --  Return a call to the equality function of optional wrapper type W with
   --  operands Lhs and Rhs, for the equality of an enclosing type.

   function Optional_Access_Type (W : Entity_Id) return Entity_Id;
   --  Given an optional wrapper type W, return the access type of its
   --  component.

   function Optional_Designated_Type (W : Entity_Id) return Entity_Id;
   --  Given an optional wrapper type W, return the type designated by its
   --  component (the full view if available).

   function Optional_Conversion_OK (Typ : Entity_Id; N : Node_Id)
     return Boolean;
   --  True if expression N, which has been analyzed and could not be resolved
   --  with type Typ, can be converted to Typ by Resolve_Optional_Conversion:
   --  Typ is an optional wrapper type and N is of its designated type, or
   --  the reverse. If N is overloaded, one of its interpretations must be.

   function Optional_Types_Compatible
     (Typ    : Entity_Id;
      Actual : Entity_Id) return Boolean;
   --  True if Typ is an optional wrapper type and Actual is covered by its
   --  designated type, or Actual is an optional wrapper type whose designated
   --  type is covered by Typ. Used by Sem_Type.Has_Compatible_Type, so that
   --  overload resolution keeps the interpretations whose types differ only
   --  by an optional wrapper.

   procedure Process_Null_Inclusion (Ind : Node_Id; Context : Node_Id);
   --  Process subtype indication Ind, preceded by "null or", in Context (see
   --  Legal_Null_Inclusion): unless already done, check its legality and on
   --  success rewrite it as a reference to the optional wrapper of its type.

   procedure Resolve_Optional_Conversion (N : Node_Id; Typ : Entity_Id);
   --  N is an expression and Typ the type expected for it. If Typ is an
   --  optional wrapper type, rewrite N as the aggregate (_p => new T'(N)),
   --  where T is the designated type of Typ (implicit allocation of a copy).
   --  Otherwise N is of an optional wrapper type whose designated type is
   --  Typ, and is rewritten as N._p.all (with an access check). In both
   --  cases the result is analyzed and resolved with type Typ.

   procedure Resolve_Optional_Null (N : Node_Id; Typ : Entity_Id);
   --  Resolve the null literal N, expected to be of optional wrapper type
   --  Typ. N is rewritten as the aggregate (_p => null), except as operand
   --  of an equality operator or as the right-hand side of an assignment,
   --  where it is left as is (see Expand_Optional_Equality and Expand_
   --  Optional_Assignment).

   procedure Rewrite_Optional_Prefix (P : Node_Id);
   --  P is the analyzed prefix of a selected component, an indexed
   --  component, a slice or an array attribute, and is of an optional
   --  wrapper type. Rewrite P as P._p.all and analyze it, so that the
   --  enclosing construct applies to the designated value (with an access
   --  check when P is null).

   function Wrapper_Component_Name return Name_Id;
   --  Return the name of the component of optional wrappers ("_p"), which
   --  cannot be written in the source.

end Optional_Objects;
