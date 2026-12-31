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

--  One wrapper is generated per type T, by its first null inclusion, and
--  cached in the Optional_Wrapper field of T. The type, its access type and
--  the subprogram declarations are placed according to T only, whatever the
--  context of the null inclusion: next to the declaration of T, in the same
--  declarative region (or at the end of the freeze actions of T if it is
--  already frozen). The bodies of the subprograms need T to be frozen: they
--  are appended to the freeze actions of T (see Exp_Ch3.Freeze_Type). See
--  Make_Null_Inclusion in the body for the exceptions (among which formal
--  types and incomplete types).
--  A component of the record type being declared ("Left : null or Tree"
--  inside Tree) is processed before the components are analyzed, and the
--  access type then designates an incomplete view of the record type (see
--  Sem_Ch3.Check_Anonymous_Access_Component). The wrapper of an incomplete
--  type is also recorded on its full view when the type is completed, and
--  the full view is checked then. If the record type is the full view of a
--  private type, there is no incomplete view, and the access type designates
--  the type itself, whose entity comes from the private type declaration.

--  For a type declared neither in the main unit (or its spec) nor in the
--  unit of the null inclusion, such as String, the wrapper is declared
--  in the main unit of each compilation that needs it, with link-once
--  subprograms, and is shared by all the units analyzed in the
--  compilation (see Build_Foreign_Wrapper in the body), unless the unit
--  of the type declares one in its spec, which is then reused.

--  For a scalar type T (the first subtype, or a predefined type), "null or T"
--  denotes an inline wrapper (flag Is_Inline_Optional), a plain record that
--  owns no storage and has none of the subprograms described above:

--    type TNI is record
--       _h : Boolean := False;    --  has a value
--       _v : T;                   --  meaningful only if _h
--    end record;

--  For another subtype S of T ("null or Natural", "null or T range A .. B"),
--  "null or S" is a subtype of the wrapper of T, an itype whose field
--  Optional_Scalar_Subtype denotes S (Optional_Value_Subtype) and that is
--  cached in the field Optional_Wrapper of S. The values of all these
--  subtypes are assignable to each other: a value that is not null is checked
--  wherever it takes subtype null or S (Apply_Optional_Subtype_Check).

--  null is (_h => False, _v => <>), a T value V is (_h => True, _v => T'(V)),
--  the value of a wrapper X is X._v, with a null check (Expand_Inline_Check),
--  and equality is expanded in line (Make_Inline_Equality). Only name
--  resolution and legality treat both forms alike (Is_Optional_Type).

--  If S denotes null or V, V being a scalar subtype, "not null S" denotes V
--  itself, with or without a constraint (Exclude_Optional_Null), and "S range
--  A .. B" is processed as "null or V range A .. B" (Process_Optional_
--  Constraint). If S has predicates of its own (not those of V), the former
--  is rejected, and the latter is a subtype of S that inherits them.

--  "type T is null or range 1 .. 5", or another scalar type definition, is
--  replaced by the declarations of two types (Split_Optional_Type_Declaration):

--    type TNV is range 1 .. 5;     --  hidden type of the values
--    type T is record              --  Is_Inline_Optional
--       _h : Boolean := False;
--       _v : TNV;
--    end record;

--  T, which comes from the source, is the inline wrapper of TNV (its field
--  Optional_Wrapper denotes T): "not null T" is TNV, and "null or (subtype of
--  TNV)" is a subtype of T, with all that is said above. The enumeration
--  literals belong to TNV. The user must never see TNV (see Errout), nor lose
--  what is specified for T. The predicates, Default_Value (that of "not null
--  T"), Small, Machine_Radix and the representation of the literals concern
--  the values, and are given to TNV, whose name replaces that of T in these
--  specifications. All other aspects, representation clauses and pragmas, and
--  some attributes, are rejected. Sem_Aux.Declared_Optional_Type returns T for
--  a subtype of T or of TNV.

--  The attributes of a subtype null or V that concern its values, such as
--  First or Succ, are those of V (Use_Optional_Value_Prefix), and a use type
--  clause for it also applies to V (Add_Optional_Use_Clause).

--  Likewise, for a composite type T, "null or S" for another subtype S of T
--  ("null or String (1 .. 3)") is a subtype of the boxed wrapper of T whose
--  field Optional_Scalar_Subtype denotes S. A T value V is converted to it by
--  (_p => new S'(V)), or new S'(S (V)) for an array. A value of null or T is
--  copied if its bounds must become those of S (Apply_Boxed_Subtype_Check),
--  and so is an actual of mode out or in out if the subtypes do not match. S
--  is not frozen with null or S, as T may be recursive.

--  Supported for now: scalar subtypes, nonlimited record and array types,
--  specific tagged types (not class-wide, interface or abstract types), and
--  private types whose full view is not elementary where it is visible (where
--  only the partial view is seen, the value is held in a block whatever the
--  full view), the constraint of S, if any, not depending on a discriminant,
--  and a composite S other than the first subtype having no predicate; for a
--  type of another unit, not through a limited view, nor an incomplete type.

--  In a generic unit (not in the profile of a generic subprogram), null or
--  E for a formal type E, a type of the template or another type. For a
--  formal type or a type of the template, the wrapper is an entity of the
--  template, which generates no code. For a type declared outside of the
--  generic unit, it is the same wrapper as outside of it, so that the spec
--  and the body of the template agree. The null inclusion is processed again
--  in each instance, where null or E denotes the wrapper of the actual of E
--  (the same type as null or the actual outside of the instance). See
--  Make_Null_Inclusion in the body.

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

   type Null_Inheritance is (Regular, Without_Null, Not_Inherited);
   --  How a primitive subprogram of the ancestor of a formal derived type T is
   --  inherited by T (see Inheritance_Of_Null):
   --    Regular       : null or Ancestor, if any, is taken as another type
   --    Without_Null  : null or Ancestor is replaced by T; null cannot be
   --                    passed, nor be the result (see Check_Call_Without_
   --                    Null)
   --    Not_Inherited : not supported, T does not have the subprogram

   Optional_Equality_Visible : Boolean := False;
   --  True while an equality that has no other interpretation is analyzed
   --  with the operators of all the optional types visible, whatever the use
   --  clauses (see Sem_Ch4.Find_Optional_Equality)

   procedure Add_Optional_Use_Clause (N : Node_Id);
   --  Called by Sem_Ch8.Analyze_Use_Type for use type clause N, whose subtype
   --  mark has been analyzed. For the user, "null or V" and V are subtypes of
   --  the same type, and so are T and "not null T" if T is declared with a null
   --  inclusion. If the mark denotes null or V, insert after N the same clause
   --  for V, which the caller of Analyze_Use_Type then analyzes, and if it
   --  denotes "not null T", the same clause for T. (The equality of null or V,
   --  V being declared without a null inclusion, needs no use clause.)

   function Analyze_Move_Attribute (N : Node_Id) return Boolean;
   --  Called by Sem_Attr.Analyze_Attribute for N, a reference to attribute
   --  Move (AI22-0164-3) without expressions, whose prefix has been
   --  analyzed. Check its legality and set its type, the type of the prefix
   --  (the optional wrapper), then return True; otherwise report an error
   --  and return False. Legality rules: the prefix is a variable (not a
   --  constant, a formal parameter of mode in or a function result); it is
   --  of an optional subtype ("null or T"; other composite subtypes, which
   --  the AI also allows, are not yet supported); it is not a component
   --  that depends on a discriminant of a mutable object (as for an actual
   --  of mode in out with optional parts, see Check_Optional_Actuals); and
   --  the attribute is the value of an assignment context: the expression
   --  of an object declaration, of an assignment, of a component of an
   --  aggregate, of an actual parameter, of a return statement or of a
   --  default expression, possibly as a dependent expression of conditional
   --  expressions and through qualified expressions.

   procedure Build_Pending_Wrapper_Bodies (Typ : Entity_Id);
   --  Called when type Typ, of any kind, is frozen, after its own type support
   --  subprograms have been built. If Typ has an optional wrapper whose Adjust
   --  and Finalize bodies have not been built yet, append them to the freeze
   --  actions of Typ, unless another view of it is frozen later.

   function Begin_Deferred_Derivation (Derived_Type : Entity_Id)
     return Entity_Id;
   --  Called by Sem_Ch3.Analyze_Full_Type_Declaration when the declaration of
   --  Derived_Type is complete. If Defer_Derivation has postponed the
   --  derivation of its subprograms, declare its optional wrapper, if it has
   --  none yet, and return its parent type (Sem_Ch3 then calls Derive_
   --  Subprograms). Otherwise return Empty.

   procedure Apply_Optional_Subtype_Check
     (N          : Node_Id;
      Typ        : Entity_Id;
      No_Sliding : Boolean := False);
   --  Typ is a subtype "null or S" of an inline wrapper, and N an analyzed
   --  expression of the type of this wrapper, whose value takes subtype Typ.
   --  Unless this is known from the subtype of N, insert before N the checks
   --  that its value, if not null, belongs to S:

   --    [constraint_error when N._h and then N._v not in S'First .. S'Last]
   --    if N._h then
   --       pragma Check (Predicate, SPredicate (S (N._v)));
   --    end if;

   --  N being evaluated once. The first one depends on Range_Check, and the
   --  second one on the policy that applies to the predicate, as for an
   --  object of subtype S. The type of N does not tell its subtype to the
   --  callers: the target subtype comes from the context. Called by Checks.
   --  Apply_Constraint_Check (initializations, actuals, results, allocators,
   --  qualified expressions), Sem_Util.Aggregate_Constraint_Checks (component
   --  values), Exp_Ch5 (assignments) and Exp_Ch4 (conversions). No effect if
   --  Typ is the wrapper itself: a T value is checked when it is converted
   --  (T'(V), see Resolve_Optional_Conversion).
   --
   --  For a boxed wrapper, S being a composite subtype, the check is that of a
   --  conversion to S: N is replaced by a copy whose value is converted to S.
   --  If No_Sliding is True (N is the operand of a qualified expression), the
   --  bounds of an array are compared instead.

   function Capture_Assignment_Source (N : Node_Id) return Boolean;
   --  Called by Sem_Ch5.Analyze_Assignment for assignment statement N, before
   --  its target and its source are analyzed. If the target goes through the
   --  dereference of an optional object and the source may have side effects
   --  (function calls, which may release or replace the optional object),
   --  rewrite N so that the source is evaluated first, and the target with
   --  its checks only afterwards:

   --    declare
   --       Tmp : constant <type of the target> := Rhs;
   --    begin
   --       Lhs := Tmp;
   --    end;

   --  analyze the result and return True. If the target is of an optional
   --  wrapper type, Tmp is a variable whose value is moved into the target
   --  (see Expand_Optional_Assignment). Also, if the target is of an
   --  optional wrapper type or of a type with optional parts and the source
   --  is a conditional expression, rewrite N as an if or case statement
   --  that assigns each dependent expression (each of them is then assigned
   --  with the appropriate protocol, for example a move of a new value
   --  rather than a copy), analyze it and return True. Otherwise return
   --  False.

   procedure Capture_Boxed_Value (N : Node_Id);
   --  Replace N, a boxed optional expression, by a reference to a temporary
   --  that holds its value, on which checks can be made. The temporary owns
   --  the value: it is finalized also if N is in a branch of a conditional
   --  expression, unlike a capture by Remove_Side_Effects.

   procedure Convert_Qualified_Optional (N : Node_Id; Typ : Entity_Id);
   --  N is a qualified expression O'(...), analyzed but not resolved, whose
   --  expected type is Typ. If O and Typ are optional subtypes of the same
   --  wrapper type, and the values of O may not belong to Typ, or O has a
   --  predicate that Typ may not have, make N an explicit conversion to Typ.
   --  The operand of N may become an aggregate or a conditional expression,
   --  from which the front end strips the qualification in order to build it
   --  in place in an object of subtype Typ, without any check. It does not do
   --  so with a conversion, whose expansion
   --  checks and converts the value, once O' has been checked. As the operand
   --  of a qualified expression, N is converted to the wrapper type only: the
   --  outer qualification checks the value, whose bounds must not change.

   procedure Convert_Scalar_Optional_Operand (N : Node_Id);
   --  Called by Sem_Res for type conversion N before its resolution, its
   --  operand X being analyzed and no longer overloaded. If X is a scalar
   --  optional and the target type T2 is scalar, X is replaced by its value,
   --  with a null check; if the target is null or S2 and X is of a scalar
   --  type, X is replaced by its conversion to S2:

   procedure Convert_To_Full_Optional (N : Node_Id);
   --  If the type of N is private, and is a scalar optional in its full view,
   --  convert N to the full view: the partial view has no _h and _v.

   --    T2 (X)              ==>   T2 (X._v)
   --    <null or S2> (X)    ==>   <null or S2> (S2 (X))

   --  The scalar conversion is thus resolved and checked as any other one. X
   --  is not copied, so that the references that it contains are saved as
   --  usual in a generic template. No effect in the other cases, in which the
   --  conversion is legal as it is, or else rejected by Valid_Conversion.

   procedure Check_Abstract_Equality (N : Node_Id);
   --  Called by Sem_Res.Resolve after the resolution of equality operator N.
   --  Report an error if N compares an optional object with another one or
   --  with a value of its designated type T, and the primitive equality of
   --  T is abstract, as for two values of T.

   procedure Check_Late_Optional_Predicate (S : Entity_Id; N : Node_Id);
   --  Pragma N gives a predicate to subtype S: report an error if "not null S"
   --  or "S range A .. B" has been used before, for S or a subtype of S.

   procedure Check_Null_Exclusion_Supported (N : Node_Id; Mark : Node_Id);
   --  Mark is the analyzed subtype mark of construct N, which has a null
   --  exclusion ("not null S") and for which Exclude_Optional_Null is not
   --  called. If S is an optional subtype, report an error, make Mark denote
   --  Any_Type, and remove the null exclusion to avoid further errors.

   procedure Check_Class_Wide_Conversions
     (Expr : Node_Id;
      Typ  : Entity_Id;
      Subp : Entity_Id := Empty);
   --  Expr is the analyzed expression of a class-wide aspect (Type_Invariant'
   --  Class, Pre'Class or Post'Class) that applies to tagged type Typ or to
   --  one of its primitives. Report an error for each value of type Typ that
   --  is converted to null or Typ (passed to a function with such a parameter)
   --  and that is of type D when the aspect is inherited by a type D derived
   --  from Typ: the function has no version for null or D, and the conversion
   --  would fail there, far from the aspect. The type of the current instance
   --  (or of the controlling formals) is not Typ but a notional descendant (RM
   --  6.1.1(7), 7.3.2(5)). The conversion is replaced with null, to avoid more
   --  errors.
   --
   --  Subp is Empty when the aspect itself is analyzed. The expression of a
   --  Post'Class aspect has always been accepted there: it is only checked
   --  when it is inherited by an overriding subprogram, which is then Subp.

   procedure Check_Optional_Actuals
     (N       : Node_Id;
      Subp    : Entity_Id;
      Recheck : Boolean);
   --  Called by Sem_Res.Resolve_Actuals after the actuals of call N to Subp
   --  have been resolved. If an actual is a part of the value of an optional
   --  object (it goes through its dereference, possibly in a dependent
   --  expression of a conditional expression or in the expression of a
   --  declare expression, through qualified expressions and conversions):

   --  * Report an error if another actual denotes that optional object or
   --    an object that contains it, and one of the two is passed for an out
   --    or in out formal: the call could release the value while the formal
   --    denoting a part of it exists (Swap (X, X.Left)). Indexes that are
   --    not static are taken as equal. An actual of mode in of an elementary
   --    type that is known to be passed by copy (not explicitly aliased, no
   --    mechanism or foreign convention passing it by reference) is read
   --    before the call: it is not taken into account (Set (X, X.Count)).

   --  * Report an error if an actual is an optional object, or an object
   --    with optional parts (such types are passed by reference), that is a
   --    component depending on a discriminant of a mutable object (RM
   --    8.5.1(5), see Sem_Util.Is_Dependent_Component_Of_Mutable_Object): the
   --    call could change the discriminant while the formal exists, which
   --    the interference check does not detect (the optional object itself
   --    would be overwritten, not the value it designates).

   --  * Report an error if a part of the value of an optional object is
   --    passed for an explicitly aliased formal of a function whose result
   --    type has access values, unless the result is the prefix of a
   --    selected component: the result, kept in an object, could designate
   --    the value after it is released (Reference functions with an access
   --    discriminant). The interference check only covers the statement.

   --  * If Recheck is True (Order_Optional_Actuals or Order_Optional_Default
   --    have evaluated other actuals before, which may release or replace
   --    the optional object), check again that the optional objects in the
   --    name of the actual are not null.

   procedure Check_Inherited_Optional_Access (N : Node_Id; Subp : Entity_Id);
   --  Called for N, an Access attribute whose prefix denotes subprogram Subp.
   --  If Subp is inherited and has formals or a result of the optional
   --  wrapper of its derived type (see Defer_Derivation), report an error if
   --  a call through the access value would need a check or a conversion that
   --  is only made by a call of Subp.

   function Check_Inherited_Optional_Call
     (N    : Node_Id;
      Subp : Entity_Id) return Boolean;
   --  N is a call of subprogram Subp (or an Access attribute). If Subp is
   --  inherited and has formals or a result of the optional wrapper of its
   --  derived type (see Defer_Derivation), and an actual or the result cannot
   --  be seen as a value of the wrapper of the parent type because their
   --  representations differ, report an error and return False. Otherwise
   --  return True. Null and the default expressions are accepted.

   procedure Check_Inherited_Optional_Result
     (N    : Node_Id;
      Subp : Entity_Id);
   --  N is the expansion of a call of function Subp, which may be inherited
   --  with a result of the optional wrapper of its derived type (see Defer_
   --  Derivation). Check that the value, if not null, belongs to the derived
   --  type (its range and its predicate).

   procedure Check_Optional_Instantiation (N : Node_Id; Gen_Unit : Entity_Id);
   --  Called after the analysis of the generic actuals of the instantiation
   --  N of generic package Gen_Unit. Reject the instantiation of one of the
   --  library units that copy the representation of values of a formal type
   --  (whose internal pointer would then have two owners) with a type that
   --  has an optional part (or of an optional wrapper type): Ada.Direct_IO,
   --  Ada.Sequential_IO, Ada.Storage_IO, Ada.Task_Attributes (only for a type
   --  that may fit in an address, which it then stores directly), and the
   --  GNAT units Ada.Containers.Bounded_Holders, GNAT.Dynamic_Tables and
   --  GNAT.Table (documented as not supporting controlled types). As for
   --  the stream and image attributes, the default behavior would expose or
   --  duplicate the internal pointer. A class-wide type is also rejected
   --  (except for Ada.Task_Attributes, whose formal type is definite): a
   --  descendant may have optional parts.

   procedure Check_Optional_Renaming (N : Node_Id);
   --  Called for object renaming declaration N after the resolution of its
   --  name. Reject the renaming of a part of the value of an optional object
   --  (the value could be released while the renaming exists), also when
   --  the name is a qualified expression or a conversion whose operand is a
   --  conditional or declare expression of which a dependent expression is
   --  such a part. Renaming the optional object itself, or an optional
   --  component of an object that is not optional, is allowed.

   procedure Check_Optional_Conformance (Designator : Entity_Id);
   --  Called when no declaration has been found for the body of subprogram
   --  Designator. If a declaration of the same scope without completion
   --  differs from it only by null inclusions in its profile, report that
   --  they do not conform (the optional wrapper being a distinct type, the
   --  body would otherwise silently declare another subprogram).

   function Check_Optional_Attribute
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean;
   --  Called by Sem_Attr.Analyze_Attribute for attribute reference N, whose
   --  prefix has been analyzed and is of type Typ (or denotes type Typ).
   --  Report an error and return False for an attribute that is not
   --  supported with optional objects:

   --  * Access, Unchecked_Access and Unrestricted_Access of a part of the
   --    value of an optional object (the value may be released while the
   --    access value exists), looking through conditional expressions as
   --    for Check_Optional_Renaming;

   --  * Image, Wide_Image, Wide_Wide_Image, Img, Put_Image, Read, Write,
   --    Input and Output of a type that has an optional part (or of an
   --    optional object), unless the attribute is specified for the type or
   --    for the enclosing types of that part: the default implementation
   --    would show or stream the internal pointer. The images of scalar
   --    optionals are supported (see Expand_Optional_Put_Image). In an
   --    instance, no error is reported and the attribute raises Program_Error
   --    (see Unsupported_Optional_Attribute).

   --  Return True otherwise.

   procedure Check_Optional_Equality (Designator : Entity_Id);
   --  Called after the analysis of the specification of function Designator.
   --  Reject a user-defined "=" or "/=" whose operands are of an optional
   --  wrapper type (not yet supported).

   procedure Check_Optional_Completion (Inc_T : Entity_Id; N : Node_Id);
   --  Called when the incomplete type Inc_T, which has an optional wrapper, is
   --  completed by declaration N. Reject the completion if it is a private
   --  type or extension, a task type or a protected type. Full type
   --  declarations are checked by Complete_Optional_Wrapper.

   procedure Complete_Optional_Wrapper (Full_T : Entity_Id; Inc_T : Entity_Id);
   --  Called after the analysis of the full type declaration of Full_T, if
   --  Full_T or its incomplete or partial view Inc_T (Empty if none) has an
   --  optional wrapper. Record the wrapper of Inc_T also as the wrapper of
   --  Full_T, and check that Full_T is a type supported in null inclusions;
   --  this is where a record type with a self-referencing optional component
   --  is found to be limited because of a limited component, or a private
   --  type to have an elementary full view.

   procedure Complete_Optional_Type_Declaration (T : Entity_Id);
   --  Called by Sem_Ch3.Analyze_Full_Type_Declaration for a declaration made
   --  by Split_Optional_Type_Declaration, once its type T is declared: record
   --  that T is the optional type of the type of its values, and analyze the
   --  aspects of the latter.

   procedure Convert_Inherited_Optional_Actual
     (Actual : Node_Id;
      Formal : Entity_Id);
   --  Actual is the actual, of the optional wrapper of a derived type, of a
   --  call of an inherited subprogram, and Formal the corresponding formal of
   --  the subprogram of the parent type (see Inherited_Optional_Formal), of
   --  its optional wrapper. Rewrite Actual as a view conversion to the type of
   --  Formal, and check for mode in and in out that the value belongs to its
   --  subtype (null or S).

   function Defer_Derivation
     (Parent_Type  : Entity_Id;
      Derived_Type : Entity_Id) return Boolean;
   --  Called by Sem_Ch3.Derive_Subprograms. For an untagged type D derived
   --  from Parent, a primitive subprogram of Parent whose profile has null or
   --  Parent is inherited with null or D (RM 3.4(17)). The wrapper of D has a
   --  part of type D, and cannot be declared before the declaration of D is
   --  complete, whereas the subprograms are derived in the middle of it, and
   --  overriding and hiding are decided then. So, if Parent has an optional
   --  wrapper that a primitive uses, record the derivation and return True:
   --  it is made by Analyze_Full_Type_Declaration, see Begin_Deferred_
   --  Derivation. Return False otherwise (in particular if null inclusions
   --  are not used), for a deferred derivation once it has begun, and for the
   --  derivations made for formal types and in instances for their actuals,
   --  and for the types derived from these, where such subprograms are
   --  inherited as if null or Parent were another type.

   function Derived_Optional_Type
     (Typ          : Entity_Id;
      Parent_Type  : Entity_Id;
      Derived_Type : Entity_Id) return Entity_Id;
   --  Typ is the type of a formal or of the result of a primitive subprogram
   --  of Parent_Type, or the type designated by its anonymous access type. If
   --  Typ is null or Parent_Type and the derivation of Derived_Type has been
   --  deferred (see Defer_Derivation), return the optional wrapper of Derived_
   --  Type, otherwise Empty.

   procedure Detach_Instance_Declarations (Body_Cunit : Node_Id);
   --  Called by Sem_Ch12.Build_Instance_Compilation_Unit_Nodes, for a
   --  library-level instance. The auxiliary declarations of the compilation
   --  unit of the instantiation, which becomes that of the instance body,
   --  Body_Cunit, have been relocated to that of the instance declaration,
   --  but the list is still referenced by both. Wrappers may have been
   --  declared there already (when the template of a generic unit named in
   --  the context clause was analyzed): leave them to the declaration only,
   --  as they would otherwise be translated twice.

   function Declaration_Pin_Cleanups (Scop : Entity_Id) return List_Id;
   --  Called by Exp_Ch7.Expand_Cleanup_Actions for the block or body whose
   --  scope is Scop. Return the statements that remove the pins taken by
   --  the declarations of Scop (see Process_Pin_Region), to be executed by
   --  its cleanup when the scope is left by an exception, or No_List if
   --  there are none.

   procedure Establish_Deferred_Pin_Region (N : Node_Id);
   --  Called at the start of the expansion of construct N. If N is a
   --  declaration, an assignment or a procedure call statement that contains
   --  dereferences for which no region could be established when they were
   --  expanded (see Establish_Pin_Region), and no transient scope is open,
   --  establish a transient scope for N (it is then processed by Process_
   --  Pin_Region at the end of the expansion of N).

   procedure Establish_Pin_Region (N : Node_Id);
   --  Called when N, the dereference P._p.all of the value of an optional
   --  object (or of another value of the access type of an optional
   --  wrapper), is built or expanded. Unless the interference check is
   --  suppressed, establish a transient scope for the construct that
   --  contains N (its region, see Process_Pin_Region): the statement, the
   --  declaration or the condition, looking through declare expressions.
   --  If this is not possible, N is marked so that the region is
   --  established later, for the construct that contains N, or judged by
   --  the verifier (see Verify_Pins). Also called when N is an expression
   --  with actions, after its analysis, for the dereferences of its actions
   --  and expression that could not get a region while its scope was open.

   procedure Evaluate_Optional_Name (N : Node_Id);
   --  N is the name of an object, analyzed, that goes through an optional
   --  object or denotes one, and is used before and after a call that may
   --  change the variables that it mentions. Evaluate its index expressions,
   --  bounds and access values into constants, so that it denotes the same
   --  object both times. As Exp_Util.Evaluate_Name, except that the access
   --  value of an optional object is not copied: the interference check must
   --  find the dereferences.

   procedure Finalize_Declare_Expression_Objects (N : Node_Id);
   --  Called at the end of the expansion of N, an expression with actions
   --  (a declare expression), whose value has been captured. Finalize the
   --  objects declared in the actions of N and attached to a master node
   --  (the constants of a declare expression, the temporaries made for the
   --  actuals of a call or the components of an aggregate, a function result
   --  captured by reference, Rnn.all) at the end of the actions of N, if the
   --  value of N is an elementary copy (not an access value or an address):
   --  the general finalization mechanism finalizes them at the end of the
   --  enclosing scope, after the storage of the expression is gone (a defect
   --  of the compiler with controlled objects as well, review 8: a read of a
   --  dead stack slot, which may then hold another object, and the release
   --  of the block whose address it holds). If an exception is propagated
   --  by the actions, they are still finalized by the enclosing scope.

   function First_Operation_Candidate (T : Entity_Id) return Entity_Id;
   --  T is a base type. If it has an optional type, return the first entity
   --  of its scope, otherwise Empty. The primitive operations of T, and those
   --  that only have parameters or a result of the optional type, are found
   --  by a search that starts there, whatever views of the two types they
   --  have been declared for: nothing that precedes all of them has a
   --  profile that matches.

   function Formal_Ancestor (Derived_Type : Entity_Id) return Entity_Id;
   --  If Derived_Type is derived from a formal type or, in an instance, from
   --  the subtype that stands for its actual, or is such a subtype, return the
   --  ancestor type given in the declaration of the formal type (for a formal
   --  type that is not a derived type, the formal type), otherwise Empty. If
   --  this ancestor is itself a formal type (nested generic units), its own
   --  ancestor is returned.

   procedure Hoist_Allocator_Calls (N : Node_Id);
   --  Called at the start of the expansion of allocator N. If N allocates
   --  the block of an optional object (its type is the access type of an
   --  optional wrapper) and its value is an aggregate, the components of the
   --  aggregate (and of its subaggregates) that call a function, and whose
   --  type is elementary or which are a function call, are evaluated before
   --  the allocation (Remove_Side_Effects), then the names of components
   --  that dereference optional objects (their access checks): an exception
   --  would otherwise leave the block allocated and lost. The order of
   --  evaluation of the components of an aggregate is arbitrary.

   function Expand_Mixed_Equality (N : Node_Id) return Boolean;
   --  Called at the start of the expansion of equality operator N. If N is
   --  the equality of an optional object and of a value of its designated
   --  type (see Retry_Optional_Operator), expand it, after the removal of
   --  the side effects of its operands, as
   --    Opt = Val  ==>  (if Opt._p = null then False else Opt._p.all = Val)
   --  (True and "/=" for "/="), and return True; otherwise return False.

   procedure Expand_Inline_Check (N : Node_Id);
   --  Called by Exp_Ch4.Expand_N_Selected_Component. If N is the selection of
   --  the value X._v of an inline wrapper (a scalar optional, see Is_Inline_
   --  Optional), insert before it the check that X has a value:

   --    [constraint_error when not X._h]

   --  X being evaluated once, unless access checks are suppressed. No check
   --  is made for the selections built under a test of X._h (equality).

   function Expand_Scalar_Optional_Conversion (N : Node_Id) return Boolean;
   --  Called by Exp_Ch4.Expand_N_Type_Conversion. If N converts a scalar value
   --  to null or S2 (see Convert_Scalar_Optional_Operand), rewrite it as an
   --  aggregate; if it converts a scalar optional X to null or S2, where the
   --  two wrappers are distinct types, insert before N

   --    R : constant <null or T1> := X;
   --    C : <null or S2> := null;
   --    if R._h then
   --       C := (_h => True, _v => S2 (R._v));
   --    end if;

   --  and rewrite N as C, so that the value is only read and checked if there
   --  is one. Return True in both cases, otherwise return False. A view
   --  conversion that is an actual of mode out or in out is left as is: see
   --  Exp_Ch6.Expand_Actuals, which converts the value in both directions.

   procedure Expand_Inline_Null_Assignment (N : Node_Id);
   --  Expand assignment statement N, "X := null" where X is of an inline
   --  wrapper type, as X._h := False.

   function Expand_Optional_Membership (N : Node_Id) return Boolean;
   --  N is a resolved membership test. If it involves a scalar optional (see
   --  Resolve_Optional_Membership), expand it and return True. The tested
   --  value X is evaluated once, then the choices in order, as long as none of
   --  them holds (RM 4.5.2(27.1/4)). A null X belongs to the choice null, to
   --  the optional choices that are null and to the subtypes that include
   --  null, whose predicate is not evaluated (AI22-0152-1, 4.5.2(28)).

   procedure Expand_Move_Attribute (N : Node_Id);
   --  Expand N, a reference X'Move to attribute Move whose prefix X is of an
   --  optional wrapper type W (see Analyze_Move_Attribute), as a call to the
   --  Move function of the wrapper (built with the other subprograms of the
   --  wrapper, see Make_Wrapper_Bodies):

   --    X'Move   ==>   TNIM (X, C)

   --    function TNIM (V : in out TNI; C : Boolean) return TNI is
   --    begin
   --       if C and then Pins_In_Use /= 0 and then V._p /= null then
   --          Check_Release (V._p.all'Address);
   --       end if;
   --       return R : TNI do         --  R._p is null
   --          R._p := V._p;          --  with abort deferred
   --          V._p := null;
   --       end return;
   --    end TNIM;

   --  The name X is evaluated once (an actual of mode in out), the block
   --  designated by X is transferred to the result without copy (no Adjust,
   --  no Finalize of the designated value), and X is left null. The result
   --  is a function result: the existing protocols move it into its target
   --  (an assignment, an initialization, an aggregate component, an actual,
   --  a return), and the transient scope of the construct finalizes it if
   --  it is not moved (an exception raised after the move, or a conversion
   --  to the designated type, which copies the value).

   --  Interference check: C is True unless the check is suppressed at N.
   --  Moving the value of X while its block is pinned (a reference into it
   --  is live across user code) raises Program_Error before anything is
   --  changed: the reference would otherwise silently designate a part of
   --  another object. The block keeps its address, so the pins of other
   --  blocks, keyed by address, stay valid.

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

   procedure Expand_Owned_Source_Assignment (N : Node_Id);
   --  Expand assignment statement N, whose target is of a type with optional
   --  subcomponents (flag Has_Optional_Component) and for which Source_May_
   --  Be_Owned has returned True. The standard protocol for controlled types
   --  finalizes the target before copying the source, which reads released
   --  storage when the source is part of a value owned by the target (N :=
   --  N.Next). The source is copied first (canonical semantics of RM 7.6
   --  with an anonymous object):

   --    declare
   --       Tmp : <type of Rhs> := Rhs;    --  deep copy
   --    begin
   --       Lhs := Tmp;                    --  standard protocol
   --    end;                              --  Tmp is finalized

   procedure Expand_Optional_Image_Or_Value (N : Node_Id);
   --  Expand attribute reference N, for which Is_Optional_Image_Or_Value is
   --  True, and which is not Wide_Value nor Wide_Wide_Value (which are first
   --  expanded into Value by Exp_Attr). The image of null is "NULL", and null
   --  is the value of the strings that match "null", ignoring the case.

   procedure Expand_Optional_Equality (N : Node_Id);
   --  Expand node N, an equality operator whose operands are of an optional
   --  wrapper type, possibly with one null operand.

   procedure Expand_Optional_Put_Image (N : Node_Id);
   --  N is T'Put_Image (S, X), where T is a scalar optional subtype, null or
   --  V. Expand it as V'Put_Image if X is not null, otherwise put "NULL".

   function Exclude_Optional_Null (Ind : Node_Id) return Boolean;
   --  Ind is the subtype mark or subtype indication of a construct with a null
   --  exclusion, "not null S [constraint]". If S is null or V for a scalar
   --  subtype V, the values of not null S are those of V: make the subtype
   --  mark denote V, and return True. The construct is then processed as if
   --  it were "V [constraint]". The null exclusion remains in the tree, with
   --  the name of S, as for access types: a copy of the construct is analyzed
   --  again with the same result, whether the entities are kept or reset (in
   --  an instance, S may be another subtype than in the template). Also return
   --  True if this has been done already, or after an error on S, which is
   --  reported if S has predicates other than those of V: they would be lost.
   --
   --  Return False if S is not an optional subtype: the null exclusion is
   --  only legal for an access type, which is checked by the caller, and not
   --  with a constraint, which is checked here (the parser cannot tell).

   procedure Exclude_Optional_Null (Ind : Node_Id);
   --  Same as above, ignoring the result

   function Has_Actions (N : Node_Id) return Boolean;
   --  True if expression N contains actions (of a short-circuit control
   --  form, an if or case expression or an expression with actions), where
   --  the expansion (for example the regions of the interference check) may
   --  have moved calls

   function Has_Effective_Optional_Use (N : Node_Id) return Boolean;
   --  True if the use clause that Add_Optional_Use_Clause has inserted after
   --  use clause N is effective: N has an effect, although it is not marked

   function Has_Inherited_Optional (Subp : Entity_Id) return Boolean;
   --  True if Subp is inherited and its result or one of its formals is of the
   --  optional wrapper of the derived type, or designates it (see Defer_
   --  Derivation).

   function Has_Optional_Dereference (N : Node_Id) return Boolean;
   --  True if N is a name that denotes a part of the value of an optional
   --  object, i.e. one of its prefixes (or N itself) is the dereference
   --  P._p.all of an optional object P (see Is_Optional_Dereference).

   function Has_Optional_Invariants (Typ : Entity_Id) return Boolean;
   --  True if Typ is an optional type null or T and T has invariants (also
   --  through its components, once it is frozen).

   procedure Hoist_Optional_Indexes (N : Node_Id);
   --  N is an indexed component whose prefix and index expressions have been
   --  resolved, or a slice whose prefix and range have been analyzed but not
   --  resolved (the range is then resolved here). If its prefix goes through
   --  the dereference of an optional object, or N denotes an optional
   --  object, evaluate the index expressions or bounds that may have side
   --  effects (calls, which may release or replace the optional object) into
   --  temporaries, then check again that the optional objects of the prefix
   --  are not null, so that the prefix is not evaluated (or captured by a
   --  check) before a call that may release it.

   procedure Insert_Owned_Release_Checks (N : Node_Id);
   --  Called by Exp_Ch5.Expand_N_Assignment_Statement for assignment
   --  statement N, whose target is of a type with optional subcomponents
   --  (flag Has_Optional_Component) and is finalized by the assignment.
   --  Interference check: unless it is suppressed, insert before N the
   --  checks that none of the blocks owned directly by the target is pinned,
   --  so that Program_Error is raised before the target is changed:

   --    if Pins_In_Use /= 0 then
   --       Check_Release (Lhs.C1._p.all'Address);  --  if not null
   --       ...
   --    end if;

   function Inheritance_Of_Null
     (Subp         : Entity_Id;
      Parent_Type  : Entity_Id;
      Derived_Type : Entity_Id) return Null_Inheritance;
   --  Called by Sem_Ch3.Derive_Subprograms for a primitive subprogram Subp of
   --  Parent_Type. For the formal derived type T of a generic unit, for the
   --  subtype that stands for its actual in an instance, and for the types
   --  derived from them, there may be no optional wrapper, so null or Parent_
   --  Type cannot be replaced by null or T as it is for other derived types
   --  (see Defer_Derivation).

   function Have_Value_Subtypes (T1, T2 : Entity_Id) return Boolean;
   --  True if T1 and T2 are optional subtypes null or S1 and null or S2, S1 or
   --  S2 being possibly constrained. Two boxed wrappers match as records.

   function Inherited_Optional_Formal (Formal : Entity_Id) return Entity_Id;
   --  Formal is a formal of a subprogram. If the subprogram is inherited and
   --  Formal is of the optional wrapper of the derived type (see Defer_
   --  Derivation), return the corresponding formal of the subprogram that is
   --  actually called, which is of the wrapper of another type; otherwise
   --  return Empty.

   function Inherited_Optional_Result (Subp : Entity_Id) return Entity_Id;
   --  Likewise for the result of function Subp: return the subprogram that is
   --  actually called, or Empty.

   function Inline_Discriminant_Check (N : Node_Id) return Boolean;
   --  Called by Exp_Ch4.Expand_N_Selected_Component for N, a selected
   --  component that needs a discriminant check, instead of Checks.Generate_
   --  Discriminant_Check. Interference check: unless it is suppressed, if
   --  the component has optional parts and the discriminants of the prefix
   --  P may change (its subtype is not constrained), the check is made where
   --  the component is used rather than in the actions of the enclosing
   --  construct, and True is returned: P is rewritten as
   --     (do [constraint_error when Check (P)] in P'Reference).all
   --  where the copy of P in the check is a copy of the same name (a name
   --  that may have side effects is first evaluated by a renaming, as
   --  Generate_Discriminant_Check does). A call of the construct evaluated
   --  between the check made in its actions and the use of the component
   --  could otherwise change the discriminant (an erroneous execution by RM
   --  3.7.2(4), which the interference check is meant to prevent): the
   --  component would be read, copied or released in the storage of another
   --  variant, as pointers to blocks that do not exist. Uses of the name
   --  that are captured by reference (renamed) before such a call are
   --  rejected by the verifier (see Verify_Pins). Otherwise return False.

   function Inlining_Prevented (N : Node_Id) return Boolean;
   --  Called by Exp_Ch6.Expand_Call before the front-end inlining of call N
   --  (-gnatN, or a function returning an unconstrained type). Interference
   --  check: unless it is suppressed, return True if an actual of N goes
   --  through the dereference of an optional object, so that N is not
   --  inlined. Front-end inlining replaces the call by the declaration of a
   --  renaming of the actual and the statements of the body: the region of
   --  the call, with the pins that protect the actual, would end with the
   --  renaming, before the body runs. (Back-end inlining is not affected:
   --  the call and its region remain in the expanded code.)

   function Is_Component_Invariant_Type (Typ : Entity_Id) return Boolean;
   --  Typ is the full view of a private type that has invariants, at the end
   --  of the private part of its package. Return True if it only has them
   --  through its components and is not frozen yet (see Propagate_Optional_
   --  Invariants). There is no expression to be resolved then, and the body of
   --  the invariant procedure must be built when Typ is frozen, after the
   --  types of its components: it is only known then which ones have
   --  invariants.

   function Is_Distributed_Assignment (N : Node_Id) return Boolean;
   --  True if assignment statement N is one of the assignments of the
   --  dependent expressions of a conditional expression built by Capture_
   --  Assignment_Source, which replace an assignment whose source is the
   --  conditional expression. They are marked as coming from the source, so
   --  that they are processed as the original assignment (legality checks,
   --  references and modifications of the target, Capture_Assignment_Source
   --  itself for a nested conditional expression or a target that goes
   --  through an optional object), but the warning for an assignment of an
   --  object to itself does not apply to them (X := (if C then X else null)).

   function Is_Inline_Check (N : Node_Id) return Boolean;
   --  True if N is the null check of a scalar optional X, i.e. the raise node
   --  of Constraint_Error if not X._h (see Expand_Inline_Check)

   function Is_Inline_Value (N : Node_Id) return Boolean;
   --  True if N is the selection X._v of the value of a scalar optional X

   function Is_Known_Length_Source
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean;
   --  Called by Checks.Selected_Length_Checks for expression N, whose target
   --  is of type Typ. Return True if the check is not needed, and would freeze
   --  type T of the values of an optional component too early, in a generated
   --  body that belongs to another type: N is the pointer to a value of T,
   --  which is copied or pinned, or it is the value, passed to the invariant
   --  procedure of T (see Make_Optional_Invariant_Check).

   function Is_Scalar_Optional_Conversion
     (Target_Typ  : Entity_Id;
      Operand_Typ : Entity_Id) return Boolean;
   --  True if the two types are null or S2 and null or S1, scalar optionals
   --  whose wrappers are distinct types: a conversion between them applies to
   --  the value, whereas two subtypes of the same wrapper have the same
   --  representation, and only need a check.

   function Instance_Parent_Subprogram
     (Subp         : Entity_Id;
      Derived_Type : Entity_Id) return Entity_Id;
   --  Subp is a primitive subprogram of the parent type of Derived_Type. If
   --  the parent type is, in an instance, the actual of a formal type derived
   --  from A, and a primitive subprogram of A with formals or a result null or
   --  A has been inherited by the actual or overridden for it, return the
   --  subprogram of A, whose profile is that known in the generic unit;
   --  otherwise return Empty.

   function Is_Deferred_Derivation (Derived_Type : Entity_Id) return Boolean;
   --  True if the derivation of the subprograms of Derived_Type has been
   --  deferred and has begun (see Defer_Derivation).

   function Is_Optional_Image_Or_Value (N : Node_Id) return Boolean;
   --  True if N is a reference to an image or value attribute (Image, Value and
   --  their wide variants) whose prefix denotes an inline optional subtype,
   --  without predicate of its own. The prefix is not replaced by the subtype
   --  of the values (see Use_Optional_Value_Prefix), as null is a value too.
   --  False for the actual of a generic formal type, whose image attributes
   --  are not supported yet (see Unsupported_Optional_Attribute).

   function Is_Optional_Primitive_Of
     (T    : Entity_Id;
      E    : Entity_Id;
      Subp : Entity_Id) return Boolean;
   --  E is subprogram Subp or one of its formals, and T a type. True if E is
   --  of type null or T, or of an anonymous access type designating it, and
   --  Subp is a subprogram of the program, and not one that supports the
   --  optional wrapper of T.

   function Is_Optional_Type (T : Entity_Id) return Boolean;
   --  True if T is an optional wrapper of either form: boxed (Is_Optional_
   --  Wrapper) or inline (Is_Inline_Optional). Only name resolution and
   --  legality may treat both forms alike.

   function Make_Default_Predicate_Check
     (Target : Node_Id;
      Typ    : Entity_Id) return Node_Id;
   --  Target denotes a component whose value, of optional subtype Typ held in
   --  a block, has just been built in place by an initialization procedure.
   --  Return the check of the predicate of Typ. If it fails, the value is
   --  released, as the initialization procedure does not finalize the
   --  component yet.

   function Make_Inherited_Actual_Checks
     (Ref  : Node_Id;
      Typ  : Entity_Id;
      From : Entity_Id) return List_Id;
   --  From is the optional wrapper of a derived type, and Ref a name of the
   --  wrapper of one of its ancestors, or of From, which holds a value of an
   --  actual of the derived type. Typ is the type of the formal of the
   --  subprogram of the ancestor. Return the statements that check, for a
   --  scalar type, that the value, if not null, belongs to the subtype of the
   --  formal: the derived type may have values that its ancestor has not (type
   --  D is new T'Base). Copies of Ref are used.

   function Make_Inherited_Optional_Checks
     (Ref  : Node_Id;
      Typ  : Entity_Id;
      From : Entity_Id) return List_Id;
   --  Typ is the optional wrapper of a derived type D, From that of one of its
   --  ancestors, and Ref a name of one of these types, which holds a value
   --  that comes from a subprogram of the ancestor. Return the statements that
   --  check, if the value is not null, that it belongs to D (its range and
   --  predicate). Copies of Ref are used.

   function Make_Null_Or_Else
     (Ref  : Node_Id;
      Typ  : Entity_Id;
      Expr : Node_Id) return Node_Id;
   --  Ref is a name of optional type Typ. Return the condition that it is null
   --  or else Expr is True.

   function Make_Optional_Invariant_Check
     (Ref : Node_Id;
      Typ : Entity_Id) return Node_Id;
   --  Called by Exp_Util.Build_Invariant_Procedure_Body. Ref denotes, without
   --  side effects, a component of type Typ of the object whose invariants
   --  are checked, and Has_Optional_Invariants (Typ) is True. Return the check
   --  of the invariants of its value, or Empty if they are ignored:

   --    if Ref._p /= null then     --  Ref._h for an inline wrapper
   --       <T>Invariant (Ref._p.all);
   --    end if;

   function Make_Optional_Subtype_Checks
     (Ref       : Node_Id;
      Typ       : Entity_Id;
      Predicate : Boolean := True) return List_Id;
   --  Return the checks described under Apply_Optional_Subtype_Check for Ref,
   --  a name free of side effects, which is copied (an empty list if they
   --  are all suppressed)
   --  The predicate is left out if Predicate is False.

   function Make_Optional_Subtype_Valid
     (Pref : Node_Id;
      Typ  : Entity_Id) return Node_Id;
   --  Return the value of Pref'Valid_Scalars where Typ, the type of Pref, is
   --  "null or S" with S a subtype other than the first subtype:

   --    not Pref._h or else (Pref._v'Valid and then Pref._v in S)

   function Make_Inline_Equality
     (Typ       : Entity_Id;
      Lhs, Rhs  : Node_Id;
      Primitive : Boolean   := False;
      Outer     : Entity_Id := Empty) return Node_Id;
   --  Build the equality of Lhs and Rhs, of the inline wrapper type Typ, which
   --  must be free of side effects (they are copied) and may not have been
   --  analyzed yet:

   --    Lhs._h = Rhs._h and then (not Lhs._h or else Lhs._v = Rhs._v)

   --  A volatile operand is read once, into a constant. Outer is the type of
   --  the enclosing objects if Lhs and Rhs are components of them.

   --  If Primitive (a direct comparison of two optionals), _v is compared
   --  with the user-defined primitive "=" of its type if there is one;
   --  otherwise (equality of an enclosing type) with the predefined one.

   function Optional_Copy_Needed
     (Actual : Node_Id;
      Formal : Entity_Id) return Boolean;
   --  True if Formal is of an inline wrapper type and passing Actual for it
   --  needs a check, before the call or after it (of the value of an out or
   --  in out formal against the subtype of the actual): Actual is then passed
   --  by copy, so that a value that fails a check is never stored in it.
   --  The value that an out formal gets from the actual is not checked, as for
   --  an access type (RM 6.4.1(12)).

   function Optional_Initial_Value
     (Actual : Node_Id;
      Formal : Entity_Id) return Node_Id;
   --  The expression that gives its initial value to the copy of Actual that
   --  is passed for Formal: Actual or, for an out formal of an inline wrapper
   --  type, the operand of the view conversions, whose subtype is not checked
   --  before the call.

   function Optional_Value_Subtype (W : Entity_Id) return Entity_Id;
   --  W is an optional wrapper of either form, or a subtype of it. Return the
   --  subtype S of "null or S", to which the values that are not null belong.

   function Optional_Value_Type (W : Entity_Id) return Entity_Id;
   --  The type T of optional wrapper W of either form ("null or T"). For a
   --  scalar optional, T is the first subtype, the type of component _v: null
   --  or S, for another subtype S of T, is a subtype of null or T, see
   --  Optional_Value_Subtype.

   function Has_Inline_Value (N : Node_Id) return Boolean;
   --  True if expression N contains the value X._v of a scalar optional X, so
   --  that its evaluation makes a null check

   function Is_Converted_Optional_Value (N : Node_Id) return Boolean;
   --  True if N is the qualified expression S'(Val) of an implicit conversion
   --  of the value Val to null or S (see Resolve_Optional_Conversion)

   function Is_Optional_Aggregate (N : Node_Id) return Boolean;
   --  True if N is an aggregate of an optional wrapper type built by the
   --  compiler, i.e. (_p => <expression>).

   function Is_Static_Optional_Aggregate (N : Node_Id) return Boolean;
   --  True if N is the aggregate built for the conversion of a static value,
   --  or of null, to a scalar optional type

   function Is_Optional_Dereference (N : Node_Id) return Boolean;
   --  True if N is the dereference P._p.all of the value designated by P, an
   --  expression of an optional wrapper type.

   function Is_Optional_Wrapper_Reference (N : Node_Id) return Boolean;
   --  True if N is a reference to an optional wrapper type, as produced by
   --  the rewriting of a subtype indication with a null inclusion. Used to
   --  avoid processing a null inclusion twice (reanalysis, copies of trees).

   function Known_In_Optional_Subtype
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean;
   --  Typ is a subtype of a wrapper, and N an expression of the type
   --  of the wrapper. True if the value of N is known to be null or to belong
   --  to the subtype S of Typ, null or S. The type of N is only relied upon
   --  for the names, calls and conversions: the context gives its subtype to
   --  the other expressions (conditional expressions, for example).

   function Legal_Null_Inclusion
     (Ind      : Node_Id;
      Context  : Node_Id;
      Self_Typ : Entity_Id := Empty) return Boolean;
   --  Ind is a subtype indication preceded by "null or", Context is the
   --  declaration or component definition that contains it. Return True if a
   --  wrapper can be generated for Ind in this context, otherwise post an
   --  error on Ind and return False. If Self_Typ is present, Ind denotes the
   --  record type Self_Typ that is being declared (a self-referencing
   --  component). Otherwise the subtype mark of Ind is analyzed; in an
   --  instance, the actual of a formal type is checked (see Wrapped_Type in
   --  the body), and an error is then reported as an instantiation error.

   procedure Make_Null_Inclusion
     (Ind      : Node_Id;
      Context  : Node_Id;
      Self_Typ : Entity_Id := Empty);
   --  Ind and Context are as for Legal_Null_Inclusion, which must have
   --  returned True. Find or generate the optional wrapper of the type of Ind
   --  and rewrite Ind as a reference to the wrapper. If Self_Typ is present,
   --  its incomplete or partial view must have been declared already. If Ind
   --  has a constraint (scalar types only), a subtype with this constraint is
   --  declared before the declaration that contains Ind; Ind is rewritten as
   --  Any_Type if this subtype is illegal or not supported.

   function Make_Optional_Equality_Call
     (W   : Entity_Id;
      Lhs : Node_Id;
      Rhs : Node_Id) return Node_Id;
   --  Return a call to the equality function of optional wrapper type W with
   --  operands Lhs and Rhs, for the equality of an enclosing type.

   function Make_Optional_Null_Checks (Nam : Node_Id) return List_Id;
   --  Return the list of the checks (raise Constraint_Error if null) of the
   --  optional objects whose value name Nam goes through, outermost first,
   --  for a new evaluation of Nam (empty if access checks are suppressed).
   --  Used for the copy back of a parameter passed by copy, after the call
   --  (which may have released or replaced an optional object).

   procedure Note_Copy_In_Renaming (Var : Entity_Id);
   --  Called by Exp_Ch6.Expand_Actuals for Var, the renaming of an elementary
   --  actual that is a part of the value of an optional object, passed by
   --  copy for an out or in out formal: Var is used only before the call
   --  (the copy back after the call evaluates the name of the actual again),
   --  so it is not a reference that lives across the call (see Process_Pin_
   --  Region).

   function Needs_Optional_Conversion
     (N    : Node_Id;
      Subp : Entity_Id) return Boolean;
   --  N is a subprogram call, and Subp one of its interpretations. True if an
   --  actual of N has not the type of the corresponding formal of Subp, but
   --  can be converted to it (between T and null or T). Used to prefer the
   --  interpretations that need no such conversion (Sem_Type.Disambiguate).

   --  For the language, T, not null T and null or T are subtypes of a single
   --  type, so that operators whose profiles differ only by null inclusions
   --  are homographs: a user-defined "+" for null or T hides the predefined
   --  "+" of T (RM 8.3, 8.4). The visibility rules of the compiler are those
   --  of operators without null inclusions, with the three functions below.
   --  An interpretation of an operator node (or call) that is a user-defined
   --  operator returning null or T is recorded with type T, so that it is
   --  compared with the other ones; the node gets type null or T when it is
   --  chosen (Sem_Res.Select_Optional_Operator).

   function Has_Optional_Interp
     (N           : Node_Id;
      Inline_Only : Boolean := False) return Boolean;
   --  True if N, which may be Empty, has an interpretation of an optional type
   --  (an optional scalar type if Inline_Only is True)

   function Has_Other_Optional_Interp
     (N     : Node_Id;
      Typ   : Entity_Id;
      Found : Entity_Id) return Boolean;
   --  N is overloaded, its context accepts the types covered by Typ and its
   --  interpretation of type Found has been chosen. True if N may also be a
   --  scalar optional whose values are of another acceptable type.

   function Same_Profile_Without_Null (E1, E2 : Entity_Id) return Boolean;
   --  E1 and E2 are subprograms, entries or enumeration literals (E1 may also
   --  be a predefined operator). True if their profiles are type conformant
   --  apart from null inclusions: T, not null T and null or T are subtypes of
   --  the same type (RM 6.3.1(15)).

   function Same_Type_Without_Null (T1, T2 : Entity_Id) return Boolean;
   --  True if optional objects are used and T1 and T2 have the same base type
   --  apart from null inclusions

   function Type_Without_Null (T : Entity_Id) return Entity_Id;
   --  The type of the values of T if T is an optional type, otherwise T

   function Operand_Type_Without_Null (T : Entity_Id) return Entity_Id;
   --  The type of an operand of type T of a predefined operator other than
   --  "=" and "/=": the type of its values if T is the type of a scalar
   --  optional, otherwise T.

   function Optional_Access_Type (W : Entity_Id) return Entity_Id;
   --  Given an optional wrapper type W, return the access type of its
   --  component.

   function Optional_Conditional_Type (T1, T2 : Entity_Id) return Entity_Id;
   --  T1 and T2 are the types of two dependent expressions of a conditional
   --  expression, which are not compatible. If one of them is an optional
   --  wrapper type and the other its designated type, return the first;
   --  if one of them is the type of the null literal and the other one is a
   --  type that has an optional wrapper (or the type of an aggregate),
   --  return the wrapper (or the type of the aggregate); otherwise return
   --  Empty. The expected type then determines how each dependent expression
   --  is converted (see Resolve_Optional_Conversion).

   function Optional_Designated_Type (W : Entity_Id) return Entity_Id;
   --  Given an optional wrapper type W, return the type designated by its
   --  component (the full view if available).

   function Optional_Conversion_OK
     (Typ            : Entity_Id;
      N              : Node_Id;
      Overloaded_Val : Boolean := False) return Boolean;
   --  True if expression N, which has been analyzed and could not be resolved
   --  with type Typ, can be converted to Typ by Resolve_Optional_Conversion:
   --  Typ is an optional wrapper type and N is of its designated type, or
   --  the reverse. If N is overloaded and Typ is an optional wrapper type,
   --  one of its interpretations must be. If N is overloaded and Typ is not an
   --  optional wrapper type, return False unless Overloaded_Val is True (it
   --  is when there is no other possibility, so that no call that is legal
   --  otherwise becomes ambiguous), and exactly one of the optional types of N
   --  must be convertible to Typ.

   function Optional_Rewritten_Operand (N : Node_Id) return Node_Id;
   --  If N is the result of the rewriting of an expression E during its
   --  analysis or resolution, as the dereference E._p.all of an optional
   --  object (see Rewrite_Optional_Prefix and Resolve_Optional_Conversion),
   --  as the implicit allocation (_p => new T'(E)) or as the qualified
   --  expression T'(E) (see Retry_Optional_Operator), return E, otherwise
   --  Empty. Used by Sem_Ch12.Save_Global_References: the references in E
   --  are saved in the generic template, the rewriting being done again in
   --  each instance.

   function Optional_Subtype_Within (Sub1, Sub2 : Entity_Id) return Boolean;
   --  True if the values of Sub1 are known to belong to Sub2, two subtypes of
   --  the same wrapper

   function Optional_Types_Compatible
     (Typ    : Entity_Id;
      Actual : Entity_Id) return Boolean;
   --  True if Typ is an optional wrapper type and Actual is covered by its
   --  designated type, or Actual is an optional wrapper type whose designated
   --  type is covered by Typ. Used by Sem_Type.Has_Compatible_Type, so that
   --  overload resolution keeps the interpretations whose types differ only
   --  by an optional wrapper.

   function Optional_Objects_Used return Boolean;
   --  True if a null inclusion has been processed in the current compilation

   procedure Order_Aggregate_Moves (N : Node_Id);
   --  Called at the start of the expansion of aggregate N. If N is a record
   --  aggregate whose components are named, move to the end of its list the
   --  components whose value is moved (see Expand_Move_Attribute), possibly
   --  in a subaggregate: the order of evaluation of the components of an
   --  aggregate is arbitrary, and the aggregate may be built in place (in
   --  an object, or in the block of an optional object, whose parts are not
   --  all finalized if an exception is raised: see Exp_Aggr), so that no
   --  other component may raise an exception after a moved value has been
   --  stored.

   procedure Order_Optional_Actuals
     (N       : Node_Id;
      Subp    : Entity_Id;
      Risky   : out Boolean;
      Hoisted : out Boolean);
   --  Called by Sem_Res.Resolve_Actuals before the actuals of call N to Subp
   --  are resolved. Risky is set if an actual whose formal is out or in out,
   --  or passed by reference, goes through the dereference of an optional
   --  object (a risky actual); the default expression of a formal without
   --  actual is considered as its actual. In this case, every explicit
   --  actual of mode in that may have side effects (a call, which may
   --  release or replace the optional object) is resolved and evaluated
   --  into a temporary first, and Hoisted is set if there is one. The name
   --  of the risky actual and its checks are then evaluated afterwards (see
   --  Check_Optional_Actuals). Default actuals are processed when they are
   --  inserted, see Order_Optional_Default.

   procedure Order_Optional_Default
     (F       : Entity_Id;
      Actual  : Node_Id;
      Hoisted : in out Boolean);
   --  Called by Sem_Res.Resolve_Actuals after the insertion and resolution of
   --  Actual, the default actual of formal F, in a call for which Order_
   --  Optional_Actuals has set Risky. If Actual may have side effects, it is
   --  evaluated into a temporary (before the call, and before the evaluation
   --  of the names of the risky actuals, which takes place at the call), and
   --  Hoisted is set.

   procedure Prepare_Optional_Derivation (N : Node_Id);
   --  Called by Sem_Ch3.Analyze_Full_Type_Declaration for N, the declaration
   --  "type D is new S [constraint]" of a derived type. If S is an optional
   --  scalar subtype, then so is D (RM 3.4(6.1)), whose values are those of a
   --  type derived from that of the values of S. Make N the declaration

   --    type D is null or new not null S [constraint];

   --  which is not Ada, but processed by Split_Optional_Type_Declaration like
   --  other type definitions with a null inclusion. The subprograms of S are
   --  derived for the type of the values once D is declared, because D takes
   --  the place of S in their profiles (see Defer_Derivation). Do nothing for
   --  formal types and record extensions.

   procedure Process_Null_Inclusion (Ind : Node_Id; Context : Node_Id);
   --  Process subtype indication Ind, preceded by "null or", in Context (see
   --  Legal_Null_Inclusion): unless already done, check its legality and on
   --  success rewrite it as a reference to the optional wrapper of its type.

   function Same_Optional_Predicates (T1, T2 : Entity_Id) return Boolean;
   --  True if T1 and T2, two subtypes of the same inline wrapper, have the
   --  same predicates. Unlike in Sem_Eval.Predicates_Match, they need not be
   --  frozen: a subtype inherits the predicates of its parent when frozen.

   procedure Process_Optional_Constraint (Ind : Node_Id);
   --  Ind is a subtype indication with a constraint, "S range A .. B". If S is
   --  null or V for a scalar subtype V, the subtype includes null and its
   --  other values are those of V range A .. B: process Ind as the null
   --  inclusion null or V range A .. B, i.e. rewrite it as a reference to a
   --  subtype of the optional wrapper, and set the flag Null_Inclusion_Present
   --  of the construct. An error is reported if this is not supported in the
   --  construct. No effect if S is not such a subtype.

   function Propagate_Optional_Invariants (Typ : Entity_Id) return Boolean;
   --  Called by Freeze for the type Typ of a component of a record or array
   --  type that is being frozen. If Typ is null or T, return True if T has
   --  invariants, which are then part of those of the enclosing type, as for a
   --  component of type T. The latter would be frozen first, whereas T may
   --  not be frozen yet if the component is optional (for example mutually
   --  recursive types): T is then given in advance the flag and the
   --  declaration of the invariant procedure that its components call for.

   function Pin_Adjusted_Parts
     (Typ   : Entity_Id;
      Stmts : List_Id) return List_Id;
   --  Stmts are the statements of the deep adjustment procedure of type Typ
   --  (see Exp_Ch7.Make_Deep_Proc), whose formal V is a copy made bitwise of
   --  a value. If Typ (not an optional wrapper) has optional parts and its
   --  adjustment may execute user code, return Stmts preceded by the pins
   --  (on the group stack) of the blocks that V owns directly, which are
   --  still those of the source of the copy, and followed by their removal
   --  (also if Stmts propagate an exception); otherwise return Stmts. A user
   --  Adjust of a part could otherwise release a block of the source (the
   --  copy would then be made from freed memory), as the generated Adjust of
   --  an optional wrapper prevents for the blocks of its source.

   procedure Pin_Iterator_Name (Decl : Node_Id);
   --  Called by Sem_Ch5.Analyze_Iterator_Specification after the insertion
   --  and analysis of Decl, the renaming of the name of an iterator
   --  specification (the domain of iteration of a loop, whose body has not
   --  been analyzed yet), when the name is not an entity. Interference check:
   --  unless it is suppressed, the dereferences of optional objects in the
   --  name pin the blocks they designate, and the pins are removed when the
   --  loop is left (see Wrap_Pinned_Loop).

   procedure Process_Pin_Region (N : Node_Id);
   --  Called by Expander.Expand for N, the node of a transient scope, after
   --  its expansion and before it is wrapped. Interference check: if the
   --  region of N (N and the actions of the transient scope) contains both a
   --  dereference of the value of an optional object and a call that may
   --  execute user code (a subprogram or entry call, explicit or implicit,
   --  such as a user-defined Adjust, Finalize or "=", other than calls to the
   --  run-time library and to the subprograms of the optional wrappers whose
   --  designated type does not reach user code), then each dereference pins
   --  the heap block it designates when it is evaluated:

   --    Ptr.all   ==>   (do
   --                        Tmp : constant TNIR := Ptr;
   --                     begin
   --                        if Tmp /= Slot then
   --                           <unpin Slot>;   --  only if Slot is not null
   --                           Pin (Tmp.all'Address);
   --                           Slot := Tmp;
   --                        end if;
   --                     in Tmp).all

   --  with one Slot : TNIR := null per dereference, declared at the start of
   --  the region, and the pins are removed when the region is left, also by
   --  an exception or an abort (cleanup actions of the transient block, or,
   --  for a declaration, statements after it and the cleanup of the
   --  enclosing scope, see Declaration_Pin_Cleanups):

   --    if Slot /= null then
   --       if Unpin (Slot.all'Address) then TNID (Slot); end if;
   --       Slot := null;
   --    end if;

   --  where TNID is the Release procedure of the wrapper (a value detached
   --  while it was pinned is released by its last unpin). Releasing or
   --  replacing a pinned value raises Program_Error (see Expand_Optional_
   --  Assignment and the Finalize procedure of the wrappers).

   procedure Wrap_Pinned_Loop (N : Node_Id; Iter : Entity_Id);
   --  Called by Exp_Ch5.Expand_N_Loop_Statement for N, a loop over an array
   --  or a container that has been expanded, Iter being the entity named by
   --  the iterator specification (before the expansion). Interference check:
   --  if Iter is the renaming of a name through the dereference of optional
   --  objects, declared before the loop by Sem_Ch5.Analyze_Iterator_
   --  Specification, the blocks have been pinned by the renaming (see
   --  Process_Pin_Region) and the pins are removed when the loop is left,
   --  also by an exception: N is rewritten as
   --    declare
   --       <slots, renaming and other declarations made for the loop>
   --    begin
   --       <loop>
   --    at end
   --       <unpin>
   --    end;

   function Replace_Optional_Target_Names (N : Node_Id) return Boolean;
   --  Called by Sem_Ch5.Analyze_Assignment for assignment statement N, before
   --  its target and its source are analyzed. If the source of N has target
   --  names (@) and the target, of an elementary type, goes through the
   --  dereference of an optional object and denotes an object, or a part of
   --  one through components, dereferences of optional objects and indexed
   --  components, replace each target name by a copy of the target and
   --  clear Has_Target_Names (N):

   --    X.A.C := (@ + F (Y)) mod 9   ==>   X.A.C := (X.A.C + F (Y)) mod 9

   --  The index expressions of the target that are not static or constant
   --  are first evaluated once into constants (the target name is evaluated
   --  before the source, RM 5.2.1(7/5)); N is then rewritten as a block
   --  that declares them, which is analyzed, and True is returned:

   --    declare
   --       I : constant Index := Expr;
   --    begin
   --       X.V (I) := X.V (I) + F (Y);
   --    end;

   --  The target then denotes the same object whenever it is evaluated,
   --  unless a call of the source releases or replaces an optional object
   --  of the target or changes a discriminant on which it depends (the
   --  canonical execution is then erroneous, RM 3.7.2(4), 13.11.2(16)). The
   --  source is evaluated first and the target afresh with its checks
   --  afterwards, as for X.A.C := X.A.C + F (Y) (see Capture_Assignment_
   --  Source): if F releases or replaces X, the assignment raises
   --  Program_Error (the read of the target is pinned across the call) or
   --  Constraint_Error (a check of the target made again after the call),
   --  or it is made to the new value of X if no reference to the old one is
   --  held across the call. Not done when a target name is in a construct
   --  of the source that declares names (declare, quantified and iterated
   --  expressions), where the copy of the target could denote another
   --  object, nor when the source is a target name. Return False if N has
   --  not been rewritten as a block.

   function Resolve_Mixed_Equality
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean;
   --  Called at the start of the resolution of equality operator N with
   --  type Typ. If N is the equality of an optional object and of a value of
   --  its designated type (see Retry_Optional_Operator), resolve the first
   --  operand with its own type and the second one with the designated
   --  type, and return True (N is then expanded by Expand_Mixed_Equality);
   --  otherwise return False.

   function Has_Removed_Null (Subp : Entity_Id) return Boolean;
   --  True if Subp is inherited Without_Null (see Null_Inheritance), or is a
   --  renaming of such a subprogram

   function Is_Derived_From_Formal (Typ : Entity_Id) return Boolean;
   --  Typ is a derived type. True if it is a formal derived type, the subtype
   --  that stands for the actual of one, or is derived from these.

   function Check_Call_Without_Null
     (N   : Node_Id;
      Nam : Entity_Id) return Boolean;
   --  Has_Removed_Null (Nam) is True, and N is a call to it whose actuals are
   --  not resolved yet. Report the actuals and the contexts that would need
   --  null. Return True if N must be replaced by a call to the subprogram of
   --  the ancestor (see Rewrite_Call_Without_Null).

   procedure Rewrite_Call_Without_Null (N : Node_Id; Nam : Entity_Id);
   --  Replace N, a call to Nam whose actuals are resolved, by a call to the
   --  subprogram of the ancestor, with conversions of the actuals and of the
   --  result, and resolve it. This is also done if N is only preanalyzed: the
   --  expansion of N must not take the result, if converted, for that of a
   --  call, which would need no adjustment.

   function Qualify_Dependent_Optional
     (Expr : Node_Id; Typ : Entity_Id) return Node_Id;
   --  Expr is a dependent expression of a conditional expression of subtype
   --  Typ, null or S, S being composite. Return Typ'(Expr), by which Expr is
   --  replaced. The value of Expr slides to S, as if there were no conditional
   --  expression, so Expr is converted first unless its value is known to
   --  belong to Typ, or it is itself a conditional expression, whose dependent
   --  expressions are treated in the same way.

   procedure Qualify_Intrinsic_Operands (N : Node_Id; Nam : Entity_Id);
   --  N is an operator that denotes the intrinsic function Nam and is about to
   --  be resolved. The operands of such an operator are converted without any
   --  check of their types (see Resolve_Intrinsic_Operator in Sem_Res): first
   --  qualify the optional ones by the types of the formal parameters, so that
   --  they are values (with a null check). They are not resolved here, as the
   --  resolution of N reports the operands whose type is not the right one.

   procedure Resolve_Optional_Conversion (N : Node_Id; Typ : Entity_Id);
   --  N is an expression and Typ the type expected for it. If Typ is an
   --  optional wrapper type, rewrite N as the aggregate (_p => new T'(N)),
   --  where T is the designated type of Typ (implicit allocation of a copy).
   --  Otherwise N is of an optional wrapper type whose designated type is
   --  Typ, and is rewritten as N._p.all (with an access check). In both
   --  cases the result is analyzed and resolved with type Typ.

   procedure Check_Static_Null_Operand (N : Node_Id);
   --  N is a resolved operator. Report an error if it is a static expression
   --  with an operand that is a static constant whose value is null: it is
   --  illegal, as it raises Constraint_Error (RM 4.9(34)). There is no error,
   --  but the check at run time, in an instance and where N may be not
   --  evaluated, such as (if C = null then 0 else C + 1).

   function Resolve_Optional_Membership (N : Node_Id) return Boolean;
   --  N is an analyzed membership test. If its left operand or a choice (value
   --  or subtype mark) is a scalar optional, or if one of several choices has
   --  such an operand, resolve the operands and return True: an optional one
   --  is resolved with its own type, the others with the type of its values.

   procedure Resolve_Optional_Operands (N : Node_Id);
   --  N is a predefined operator other than "=" and "/=" that is about to be
   --  resolved: replace the operands that are scalar optionals by their value
   --  (with a null check), so that N is resolved as if they were declared
   --  without null. An overloaded operand is converted later, when it is
   --  resolved with the type given by N. The type of N is set to Any_Type
   --  after an error.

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

   function Retry_Optional_Operator (N : Node_Id) return Boolean;
   --  Called by Sem_Ch4.Operator_Check for operator N when no interpretation
   --  has been found for it. If an operand of N is of an optional wrapper
   --  type, without other interpretation:

   --  * For "=" and "/=" with another operand that may be of the designated
   --    type of the wrapper (not null), N is recorded as such a mixed
   --    equality (resolved and expanded by Resolve_Mixed_Equality and
   --    Expand_Mixed_Equality), its type is set to Boolean and True is
   --    returned: X = V is False if X is null, otherwise the equality of the
   --    values, in both operand orders.

   --  * For another predefined operator with scalar optionals, none of the
   --    operators of their values applies (see Operand_Type_Without_Null).
   --    The operands are replaced by their values, for the usual message. "&"
   --    is not supported yet.

   --  * For another operator ("&", relational and logical operators), each
   --    such operand is rewritten as its value (with an access check, as for
   --    a prefix, see Rewrite_Optional_Prefix), N is analyzed again (an
   --    error is then reported as usual if no interpretation is found) and
   --    True is returned.

   --  Otherwise return False. The programs that do not use null inclusions
   --  are not affected (N has no interpretation).

   procedure Rewrite_Optional_Conversion_Operand (N : Node_Id);
   --  Called by Sem_Ch4.Analyze_Type_Conversion for type conversion N from
   --  the source, after the analysis of its operand. If the operand is of an
   --  optional wrapper type and the target type is an array type or a type
   --  of the derivation class of the designated type (not an optional
   --  wrapper type), rewrite the operand as its value (with an access check,
   --  see Rewrite_Optional_Prefix): Id_Array (E), for E : null or Ids.

   function Rewrite_Optional_Membership (N : Node_Id) return Boolean;
   --  N is a membership test whose left operand has been analyzed and whose
   --  right operand is a subtype mark. If the left operand is of an optional
   --  type that is not scalar and the mark denotes the designated type (or a
   --  subtype of it without constraint or predicate), rewrite N as L /= null
   --  (L = null for not in), analyze it and return True: the subtype
   --  excludes null and every value of the designated type satisfies it (AI22-
   --  0152-1, 4.5.2(28)). For another subtype of the designated type, report
   --  that it is not yet supported and return True. Otherwise return False.

   function Rewrite_Optional_Set_Membership (N : Node_Id) return Boolean;
   --  N is a membership test with several choices whose left operand has
   --  been analyzed. If the left operand is of an optional type that is not
   --  scalar and a choice is a subtype mark that denotes its designated type
   --  (as for Rewrite_Optional_Membership), rewrite N as the disjunction of
   --  the tests of its choices (L /= null for such a subtype mark, L = null
   --  for null, L = C for another choice C), negated for not in, analyze it
   --  and return True. Otherwise return False.

   function Source_May_Be_Owned (N : Node_Id) return Boolean;
   --  N is an assignment statement whose target is of a type with optional
   --  subcomponents. Return True if its source may lie in storage owned by
   --  the target, conservatively: the source is a name that goes through a
   --  dereference (of an optional object or of an access value), or whose
   --  prefix is a formal parameter, unless the target and the source are
   --  parts of two distinct stand-alone objects. False for the result of a
   --  function call, and for parts of stand-alone objects that are not
   --  reached through a dereference.

   procedure Split_Optional_Type_Declaration (N : Node_Id);
   --  Called by Sem_Ch3.Analyze_Full_Type_Declaration for N, a declaration
   --  "type T is null or <scalar type definition>" that is not analyzed yet,
   --  or a derived type declaration, see Prepare_Optional_Derivation.
   --  Declare the type of the values before N, and make N the declaration of
   --  a record type (see the beginning of this package). Report an error for
   --  what is not supported: the aspects that do not concern the values, and
   --  the completion of a private or incomplete type (the null inclusion is
   --  then ignored).

   function Unsupported_Optional_Clause (Nam : Node_Id) return Boolean;
   --  Nam is the analyzed name of a representation clause. If it denotes a
   --  type declared with a null inclusion, or a subtype of such a type, report
   --  an error and return True. A clause that concerns the values of the type
   --  is supported: replace Nam by the name of the type of the values.

   function Unsupported_Optional_Pragma (N : Node_Id) return Boolean;
   --  If an argument of pragma N is the name of a type declared with a null
   --  inclusion in the current scope, report an error and return True, unless
   --  the pragma only concerns warnings or external tools. A predicate of the
   --  type is supported: it becomes that of the type of the values.

   function Unsupported_Optional_Attribute (N : Node_Id) return Boolean;
   --  True if attribute reference N, which has been analyzed, is one of the
   --  image or stream attributes of a type with optional parts that are not
   --  supported (see Check_Optional_Attribute). In an instance, it is then
   --  expanded as raising Program_Error.

   function Valid_Scalar_Optional_Conversion
     (N           : Node_Id;
      Target      : Entity_Id;
      Operand     : Node_Id;
      Report_Errs : Boolean) return Boolean;
   --  Called by Sem_Res.Valid_Conversion where Target is a scalar optional
   --  and the type of Operand is a scalar type, or a scalar optional with
   --  another wrapper. Return True if the conversion N is legal, i.e. if the
   --  same conversion between the types of the values is, and supported.
   --  Otherwise report an error if Report_Errs is True, and return False. An
   --  actual of mode out or in out is converted by a copy in each direction:
   --  the cases where this is not possible are rejected.

   procedure Verify_Pins;
   --  The verifier of the interference check, called after the expansion of
   --  the main unit (with its spec and subunits), if it uses null
   --  inclusions and code is generated. Every dereference of a value of the
   --  access type of an optional wrapper in the final tree must be in one of
   --  these states (the decisions of the regions are recorded in a table
   --  keyed by the node of the dereference, see Optional_Objects body):

   --    * pinned: it has the shape built by Pin_Dereference (or was pinned
   --      before the construct), the pointer pinned is read from the
   --      optional object where the pin is taken, and the pin is not removed
   --      before the end of the window of the dereference (see below); if
   --      its name (or the name of a renaming of it) goes through a
   --      component that depends on a discriminant that may change in place
   --      (a variant of a record component whose subtype is not
   --      constrained, or an array component whose bounds depend on such a
   --      discriminant), which no pin prevents, no call that may execute
   --      user code may come between the earliest check or fact of the
   --      dereference and the end of the reference (RM 3.7.2(4));

   --    * elided, with a recorded reason whose argument is local to the
   --      dereference (an actual passed by copy for the only call of its
   --      window, checked again; the copy in of such an actual; a sequenced
   --      operand; a null check; a block owned by a temporary; a fact of a
   --      region whose other dereferences are elided);

   --    * no region needed, judged by the verifier itself: the window of the
   --      dereference (the code that runs while the references derived from
   --      it can be used: the enclosing statement or declaration, extended to
   --      the later uses of the objects made from it, or the condition, case
   --      selector or loop range whose value is an elementary copy) contains
   --      no call that may execute user code (the same classification as
   --      the regions: Call_May_Run_User_Code). This is also checked again
   --      for the dereferences of regions without such calls;

   --    * type support: in the subprograms of an optional wrapper (or the
   --      release procedure of its access type), which pin explicitly;

   --    * not a reference: the address of a block computed for the pin
   --      table, or a block being initialized by its allocation;

   --    * suppressed: the interference check is suppressed there.

   --  Any other dereference is an error: "optional object used in a
   --  construct where interference cannot be checked (not yet supported)".
   --  With -gnatd_O, the number of dereferences in each state is listed for
   --  each unit, with the location of the rejected ones.

   procedure Warn_On_Null_Excluded (Typ : Entity_Id; Pred : Node_Id);
   --  Pred is the expression, not analyzed, of a predicate of Typ. Warn if Typ
   --  includes null and Pred, or an operand of "and" or "and then" in it, is
   --  written to exclude null: S /= null, not (S = null) or S not in null. It
   --  does not, as null satisfies any predicate (RM 3.2.4(29.2)).

   function Wrapper_Component_Name return Name_Id;
   --  Return the name of the component of optional wrappers ("_p"), which
   --  cannot be written in the source.

   function Volatile_Copy_Back
     (Actual    : Node_Id;
      Validated : Boolean := False) return List_Id;
   --  Actual is an actual of mode out or in out, after its expansion. If it is
   --  the value of an atomic or volatile scalar optional, it denotes a part of
   --  a copy of this object: return the statements to be executed after the
   --  call, and after the copy back to Actual if there is one, which make the
   --  checks of the subtype of the object and write it as a whole. Otherwise
   --  return No_List.
   --  If Validated, Actual may also be the variable made for a validity check
   --  of the value (Checks.Insert_Valid_Check), whose copy back to the copy of
   --  the object is made by Exp_Ch6.Expand_Actuals.

   function Use_Optional_Value_Prefix (N : Node_Id) return Boolean;
   --  Called by Sem_Attr.Analyze_Attribute for attribute reference N, whose
   --  prefix and expressions have been analyzed. If the prefix denotes a scalar
   --  optional subtype "null or V", and the attribute describes or operates on
   --  the values of V (First, Succ, Pos..., also Base in T'Base'First), make
   --  the prefix denote V and return True. N is then processed as V'Attr (X): a
   --  null check applies to X, and N is static if V'Attr (X) is. Otherwise, or
   --  if the subtype has a predicate of its own, return False.

end Optional_Objects;
