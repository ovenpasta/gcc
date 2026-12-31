------------------------------------------------------------------------------
--                                                                          --
--                         GNAT COMPILER COMPONENTS                         --
--                                                                          --
--                     O P T I O N A L _ O B J E C T S                      --
--                                                                          --
--                                 B o d y                                  --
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

with Accessibility;  use Accessibility;
with Aspects;        use Aspects;
with Atree;          use Atree;
with Checks;         use Checks;
with Einfo.Entities; use Einfo.Entities;
with Einfo.Utils;    use Einfo.Utils;
with Debug;          use Debug;
with Elists;         use Elists;
with Errout;         use Errout;
with Exp_Ch4;        use Exp_Ch4;
with Exp_Ch7;        use Exp_Ch7;
with Exp_Tss;        use Exp_Tss;
with Exp_Util;       use Exp_Util;
with Freeze;         use Freeze;
with GNAT.HTable;
with Ghost;          use Ghost;
with Lib;            use Lib;
with Nlists;         use Nlists;
with Nmake;          use Nmake;
with Opt;            use Opt;
with Output;         use Output;
with Restrict;       use Restrict;
with Rident;         use Rident;
with Rtsfind;        use Rtsfind;
with Sem;            use Sem;
with Sem_Aux;        use Sem_Aux;
with Sem_Cat;        use Sem_Cat;
with Sem_Ch4;        use Sem_Ch4;
with Sem_Ch6;        use Sem_Ch6;
with Sem_Ch8;        use Sem_Ch8;
with Sem_Ch13;       use Sem_Ch13;
with Sem_Eval;       use Sem_Eval;
with Sem_Mech;       use Sem_Mech;
with Sem_Res;        use Sem_Res;
with Sem_Type;       use Sem_Type;
with Sem_Util;       use Sem_Util;
with Sem_Warn;       use Sem_Warn;
with Sinfo.Nodes;    use Sinfo.Nodes;
with Sinfo.Utils;    use Sinfo.Utils;
with Sinput;         use Sinput;
with Snames;         use Snames;
with Stand;          use Stand;
with Table;
with Tbuild;         use Tbuild;
with Ttypes;         use Ttypes;
with Uintp;          use Uintp;
with Uname;          use Uname;
with Urealp;         use Urealp;

package body Optional_Objects is

   -----------------------
   -- Local Subprograms --
   -----------------------

   type User_Code_Op is (Copy_Op, Equality_Op, Finalize_Op);
   --  The operations of a type that may execute user code (see Type_May_Run_
   --  User_Code): copy (Adjust), equality, finalization.

   function Allocator_May_Run_User_Code (N : Node_Id) return Boolean;
   --  True if allocator N uses a user-defined storage pool

   function Bodies_Built (W : Entity_Id) return Boolean;
   --  True if the bodies of the Adjust and Finalize procedures of optional
   --  wrapper W have been built.

   procedure Mixed_Operands (N : Node_Id; Opt, Val : out Node_Id);
   --  N is an equality operator flagged Is_Mixed_Optional_Equality. Return its
   --  operand of an optional wrapper type in Opt and the other one in Val.

   function Make_Mixed_Equality (N : Node_Id) return Node_Id;
   --  N is an equality operator flagged Is_Mixed_Optional_Equality, whose
   --  operands have been resolved. Return the expression that replaces it,
   --  with Opt and Val the operands (see Mixed_Operands) and T the designated
   --  type:
   --    Opt = Val  ==>  (if Opt._p = null then False else Opt._p.all = Val)
   --    Opt /= Val ==>  (if Opt._p = null then True else not (...))
   --  where the equality of the values is the primitive equality of T, if
   --  user-defined, as for two optional objects (see Expand_Optional_
   --  Equality). Opt and Val are copied.

   function Build_Inline_Wrapper
     (Typ  : Entity_Id;
      Nam  : Name_Id;
      Decl : Node_Id;
      Loc  : Source_Ptr) return Entity_Id;
   --  Insert before Decl the declaration of the inline wrapper of scalar
   --  type Typ, named Nam, and return it. There are no subprograms: the type
   --  is a plain record, not controlled.

   function Make_Inline_Definition
     (Typ : Entity_Id;
      Loc : Source_Ptr) return Node_Id;
   --  Return the type definition of the inline wrapper of Typ:
   --    record
   --       _h : Boolean := False;
   --       _v : Typ;
   --    end record

   function Is_Value_Attribute (Attr : Attribute_Id) return Boolean;
   --  True if attribute Attr of a scalar subtype describes or operates on its
   --  values, and not its objects

   function Is_Inline_Candidate (Typ : Entity_Id) return Boolean;
   --  True if null or Typ is represented by an inline wrapper, i.e. Typ is a
   --  scalar type for every unit that can see it. A private type whose full
   --  view is scalar is not, since its clients see only the partial view and
   --  all units must agree on the representation.

   function Declare_Constrained_Subtype
     (Ind     : Node_Id;
      Context : Node_Id) return Entity_Id;
   --  Ind is a scalar subtype indication with a constraint, of a null
   --  inclusion in Context. Declare a subtype with it before the declaration
   --  that contains Context, and return it, or Empty after an error.

   function Declare_Internal_Subtype
     (Ind     : Node_Id;
      Context : Node_Id;
      Suffix  : String) return Entity_Id;
   --  Declare a subtype with subtype indication Ind before the declaration X
   --  that contains Context, and return it. Its name is that of X followed by
   --  Suffix.

   function Is_Scalar_Constraint (Ind : Node_Id) return Boolean is
     (Nkind (Ind) = N_Subtype_Indication
       and then Nkind (Constraint (Ind)) in N_Delta_Constraint
                                          | N_Digits_Constraint
                                          | N_Range_Constraint);
   --  True if Ind is a subtype indication with a constraint of a scalar type

   function Is_Convertible_Value (T2, T1 : Entity_Id) return Boolean;
   --  True if a value of the scalar type T1 can be converted to the scalar
   --  type T2 (RM 4.6): both are numeric, or derived from the same type

   function Is_Converted_From_Subtype
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean;
   --  True if N is the aggregate (_h => True, _v => S'(V)) made for the
   --  conversion of a scalar value (see Resolve_Optional_Conversion), or its
   --  capture by Remove_Side_Effects, S being compatible with the scalar
   --  subtype of Typ: S'(V) has already checked the predicate.

   function Is_Part_Of_Out_Formal (N : Node_Id) return Boolean;
   --  True if name N denotes a formal parameter of mode out, or a part of one,
   --  possibly through renamings: before the body assigns it, a scalar
   --  optional object has the value of the actual, passed without check, so
   --  that the subtype of N proves nothing about its value.

   procedure Insert_Boxed_Temporary
     (N    : Node_Id;
      Obj  : Entity_Id;
      Subt : Entity_Id;
      Init : Node_Id);
   --  N is a boxed optional expression. Insert the declaration of Obj, of
   --  subtype Subt, with initial value Init if present, before N. In
   --  a branch of a conditional expression, or of the statement made for
   --  it, only assign Init there, or null, and declare Obj where the
   --  finalization of the objects of the branch takes place: the machinery
   --  of Exp_Ch7 does not look into the branch, and the storage of an
   --  object declared there may be reused before the finalization.
   --
   --  The place of that declaration may be executed once for several
   --  evaluations of N (it precedes the loop if N is in the condition of a
   --  while loop). This is right because of the following invariant: each
   --  evaluation of N begins with an assignment to Obj, which releases the
   --  value of the previous evaluation, not used anymore, and the last
   --  value is released by the finalization of Obj.

   function Make_Optional_Subtype (S, W : Entity_Id) return Entity_Id;
   --  Return the subtype null or S of inline wrapper W, where S is a scalar
   --  subtype other than the first subtype of its type. This is an itype,
   --  cached in Optional_Wrapper (S): it has no declaration that would have
   --  to come before its uses, and is a clone of W for the back end.

   function Parent_Subtype (S : Entity_Id) return Entity_Id;
   --  Return S1 if S is declared by "subtype S is S1", otherwise Empty

   function Make_Optional_Predicate_Test
     (Ref : Node_Id;
      Typ : Entity_Id) return Node_Id;
   --  Typ is a subtype that includes null. If it has predicates of its own
   --  (not those of its scalar subtype), return the test that Ref satisfies
   --  them, otherwise Empty.

   function Range_Check_Needed (Typ : Entity_Id) return Boolean;
   --  Typ is null or S. True if a value of the type of S may be out of the
   --  range of S, and the check is not suppressed.

   function Within_First_Subtype (S : Entity_Id) return Boolean;
   --  S is a scalar subtype. True if its values are known to belong to the
   --  first subtype T of its type: not for T'Base range A .. B in general.

   function Make_Inline_Aggregate (Val : Node_Id) return Node_Id;
   --  Return (_h => True, _v => Val)

   function Make_Inline_Has (Pref : Node_Id) return Node_Id;
   --  Build Pref._h

   function Make_Inline_Value
     (Pref    : Node_Id;
      Checked : Boolean := True) return Node_Id;
   --  Build Pref._v. If not Checked, the selection is under a test of
   --  Pref._h and gets no null check (see Expand_Inline_Check).

   function Is_Out_Actual_Value (N : Node_Id) return Boolean;
   --  True if N, the value of a scalar optional, is an actual parameter of
   --  mode out or in out, possibly in view conversions

   procedure Capture_Volatile_Actual (Opt : Node_Id);
   --  Opt is a volatile scalar optional whose value is an actual of mode out
   --  or in out. Replace Opt with a variable that holds a copy of it: the
   --  object is read once. It is written once, as a whole, after the call (see
   --  Volatile_Copy_Back).

   procedure Check_Out_Formal_Value (N, Opt : Node_Id; Typ : Entity_Id);
   --  N is the value of Opt, converted to Typ, and an actual of mode in out.
   --  If Opt is part of a formal of mode out, whose subtype proves nothing,
   --  check the range of Typ on the way in: Expand_Actuals relies on the
   --  subtype of N, which is that of Opt, also needed for the copy back.

   procedure Capture_Optional_Operand (Opt : Node_Id);
   --  Make Opt, an optional object that is read, a name or an expression that
   --  can be evaluated several times: remove its side effects, or copy it as
   --  a whole if it is a scalar optional that is volatile, whose components
   --  must come from the same read.

   function Optional_Interp (Typ : Entity_Id; N : Node_Id) return Entity_Id;
   --  N is overloaded, and Typ is not an optional type. Return the optional
   --  type of the interpretations of N that can be converted to Typ, or Empty
   --  if there is none or if there are several such types.

   function Is_Volatile_Optional (Opt : Node_Id) return Boolean;
   --  True if Opt denotes a scalar optional that is volatile (or atomic),
   --  because of its declaration or as a part of a volatile object

   function Has_Abstract_Equality (Typ : Entity_Id) return Boolean;
   --  True if the primitive equality of Typ is abstract

   function Make_Value_Equality
     (Typ       : Entity_Id;
      Lhs, Rhs  : Node_Id;
      Primitive : Boolean) return Node_Id;
   --  Build the equality of values Lhs and Rhs of scalar type Typ: if
   --  Primitive and Typ has a user-defined primitive "=", a call to it (a
   --  comparison of optionals, or of an optional and a value), otherwise the
   --  operator (the composite equality of an enclosing type, which uses the
   --  predefined equality).

   function Build_Adjacent_Wrapper
     (Typ : Entity_Id;
      Ind : Node_Id) return Entity_Id;
   --  Build the optional wrapper of Typ, frozen or not, in the declarative
   --  region of Typ, next to its declaration, and return it (see Make_Null_
   --  Inclusion). Ind is the subtype mark of the null inclusion.

   function Build_Foreign_Wrapper (Typ : Entity_Id) return Entity_Id;
   --  Build the optional wrapper of Typ, a type declared neither in the unit
   --  of the null inclusion being processed nor in the main unit, with its
   --  bodies, in the main unit of the compilation (see Make_Null_Inclusion),
   --  and return it

   function Build_Wrapper
     (Typ    : Entity_Id;
      Desig  : Entity_Id;
      Decl   : Node_Id;
      Loc    : Source_Ptr;
      Shared : Boolean;
      Nam    : Name_Id := No_Name) return Entity_Id;
   --  Build, insert before declaration Decl and analyze the access type, the
   --  wrapper type and the declarations of the Adjust and Finalize procedures
   --  and of the equality function of an optional wrapper of type Typ, whose
   --  access type designates Desig (Typ itself or its incomplete view), and
   --  return the wrapper. If Shared is True, the wrapper gets the Ghost mode
   --  of Typ and is recorded as the optional wrapper of Typ, for reuse by
   --  other null inclusions. Otherwise it belongs to the ignored Ghost code
   --  being analyzed, is removed with it, and is not recorded. If Nam is
   --  present, it is the name of the wrapper (the names of the other
   --  entities are derived from it); otherwise a name is derived from the
   --  name of Typ.

   function Call_May_Run_User_Code (N : Node_Id) return Boolean;
   --  N is a subprogram or entry call. Return True unless it is known not to
   --  execute user code: a call to the run-time library (see Is_Safe_Run_
   --  Time_Entity), or to a subprogram of an optional wrapper or a deep
   --  adjust or finalize procedure of a type whose designated or component
   --  types do not reach user code (see Type_May_Run_User_Code).

   function Check_Wrapped_Type
     (Typ       : Entity_Id;
      Loc       : Source_Ptr;
      Inline_OK : Boolean := True) return Boolean;
   --  Check that type Typ, denoted by the subtype mark of a null inclusion,
   --  is of a kind for which an optional wrapper can be generated, otherwise
   --  post an error at Loc and return False. Only the tagged check is done
   --  for an incomplete type without full view, and a record type that is
   --  being declared is not known to be limited through its components yet;
   --  the check is then repeated on the full type, see Check_Optional_
   --  Completion and Complete_Optional_Wrapper.

   procedure Collect_Dependent_Names (N : Node_Id; Names : Elist_Id);
   --  Append to Names the expressions that expression N may denote: N
   --  itself, or, looking through qualified expressions, type conversions
   --  and parentheses, the dependent expressions of the conditional
   --  expressions and the expressions of the declare expressions of N,
   --  recursively (also when they have been expanded already). For a name
   --  whose prefix is such an expression ((if C then X.Left else Y).Data),
   --  each of these expressions followed by the rest of the name (copies
   --  that are not analyzed: X.Left.Data and Y.Data).

   function Has_Dependent_Optional_Dereference (N : Node_Id) return Boolean;
   --  True if Has_Optional_Dereference holds for one of the expressions that
   --  expression N may denote (see Collect_Dependent_Names).

   function Has_Pinnable_Part
     (N   : Node_Id;
      Typ : Entity_Id;
      Lhs : Node_Id) return Boolean;
   --  N is the source of an assignment that has been analyzed (possibly
   --  preanalyzed), Typ the type expected for it, and Lhs its target. True if
   --  its evaluation may go through the dereference of an optional object
   --  whose storage may be owned by the target: it contains such a
   --  dereference, or a subexpression of an optional wrapper type (which, in
   --  a preanalyzed expression, may be implicitly converted to the designated
   --  type), or it is of an optional wrapper type and Typ is not, and the
   --  root of that name is not a stand-alone object other than that of Lhs
   --  (see Root_Of).

   procedure Declare_Invariant_Procedure (T : Entity_Id);
   --  T is a base type that has invariants, and the expander is active. Give
   --  it the declaration of its invariant procedure if it has none yet. The
   --  body is built as usual, when T is frozen or at the end of its package.

   function Evaluated_Before (A, B : Node_Id) return Boolean;
   --  True if the evaluation of node A is complete before that of node B
   --  begins whenever both are evaluated in the same execution of their
   --  innermost common construct (in one iteration of a loop). If B is a
   --  call, its user code is considered (which runs after its actuals are
   --  evaluated). Alternatives that are mutually exclusive (of an if or a
   --  case) count as ordered.

   function Excluded_Null_Subtype (S : Entity_Id) return Entity_Id;
   --  S being null or V, return V, the subtype denoted by "not null S", if it
   --  is a scalar subtype, otherwise Empty.

   function Existing_Wrapper (Typ : Entity_Id) return Entity_Id;
   --  Return the optional wrapper of Typ (or of its incomplete view) if there
   --  is one that can be used at the current point, otherwise Empty.

   function In_Current_Unit (Typ : Entity_Id; N : Node_Id) return Boolean;
   --  True if type Typ is declared in the compilation unit containing node N,
   --  in its spec (if N is in a body) or in one of its subunits.

   function In_Generic_Template return Boolean;
   --  True if a generic template is being analyzed (including an instance
   --  within a generic unit): no code is generated for it, and nothing that
   --  is declared for it may be used outside of it (each instance is analyzed
   --  again, with the actuals). False for the analysis of the body of a
   --  subprogram for front-end inlining, which also sets Inside_A_Generic.

   function In_Template_Scope (S : Entity_Id) return Boolean;
   --  True if scope S is a generic unit, or is declared within one

   function Is_Template_Unit (E : Entity_Id) return Boolean;
   --  True if E is a generic unit, also while the body of a generic
   --  subprogram is analyzed (E then temporarily has a subprogram kind, see
   --  Sem_Ch6.Analyze_Generic_Subprogram_Body)

   function Is_Template_Entity (E : Entity_Id) return Boolean;
   --  True if entity E is declared in a generic unit (a formal type, or a
   --  type declared in its template), not in an instance of it

   function In_Early_Body return Boolean;
   --  True if the current scope is in the body of an invariant procedure or
   --  of the slice assignment procedure of an array type. It is generated by
   --  the expander when a type is frozen, and analyzed there, maybe before the
   --  designated types of its optional components are frozen.

   function In_Ignored_Ghost_Scope (E : Entity_Id) return Boolean;
   --  True if entity E is declared in an ignored Ghost scope, whose code is
   --  removed at the end of the compilation (see Ghost).

   function Insertion_Point (Context : Node_Id) return Node_Id;
   --  Return the declaration, contained in a declarative list, before which
   --  the declarations of an optional wrapper used in Context (see
   --  Legal_Null_Inclusion) are to be inserted, or Empty if there is none.

   function Is_Ancestor_Node (A, N : Node_Id) return Boolean;
   --  True if node A is N or one of its ancestors

   function Is_Captured_Source (E : Entity_Id; N : Node_Id) return Boolean;
   --  True if E is the temporary built by Capture_Assignment_Source for the
   --  source of the assignment that N replaces:

   --    declare            --  replaces an assignment from the source
   --       ...
   --       E : W := Rhs;
   --    begin
   --       ...
   --       N               --  Lhs := E
   --    end;

   function Is_Child_Of (Child, Par : Node_Id) return Boolean;
   --  True if Child is a syntactic child of Par, a member of one of its
   --  lists, or a member of the actions of Par held in a semantic field
   --  (Then_Actions, Else_Actions, Condition_Actions). False if Par is the
   --  parent of Child but no longer holds it (Child is then in a subtree
   --  shared by two constructs, or Par has been rewritten).

   function Is_Fully_Frozen (Typ : Entity_Id) return Boolean;
   --  True if type Typ and its base type are frozen and their freeze actions
   --  have already been expanded.

   function Make_Wrapper_Bodies (W : Entity_Id) return List_Id;
   --  Build (but do not analyze) the bodies of the Adjust and Finalize
   --  procedures and of the equality function of optional wrapper W, and
   --  link them with their specs.

   function Has_User_Code_Call (N : Node_Id) return Boolean;
   --  True if N contains a call that may execute user code (see Call_May_
   --  Run_User_Code), a user-defined operator or an allocator with a
   --  user-defined storage pool, also in the actions of short-circuit and
   --  conditional expressions and in nested subprogram bodies.

   function Is_Fresh_Root (D : Node_Id) return Boolean;
   --  D is a dereference of an optional object. True if the object at the
   --  root of the name of D is the result of a function call or another
   --  temporary built by the compiler for a function result or an aggregate
   --  (going through the dereferences of optional objects): no user code can
   --  name it, so the blocks it owns cannot be released while D is used, and
   --  it may be finalized before the end of the region (in the actions of a
   --  short-circuit or conditional expression), which must not find them
   --  pinned.

   function Is_Read_By_Value (D : Node_Id; Call : Node_Id) return Boolean;
   --  D is a dereference of an optional object in the region of a transient
   --  scope, and Call the only call of the region that may execute user
   --  code. True if D is part of an actual of Call for a formal of mode in of
   --  an elementary type (passed by copy), through expressions of elementary
   --  types: its value is read before the call, and the reference it yields
   --  is dead when user code runs (elision E2 of the interference check).
   --  The values of the access types of the optional wrappers (P._p) are not
   --  taken as such expressions, so that the dereferences of a name are all
   --  pinned or none is.

   function Is_Inline_Discriminant_Check (N : Node_Id) return Boolean;
   --  True if N is the expression with actions built by Inline_Discriminant_
   --  Check (or a copy of it): (do [constraint_error when ...
   --  "discriminant check failed"] in P'Reference)

   function Is_Reevaluable (E : Node_Id) return Boolean;
   --  True if name E can be evaluated again, with the same result unless a
   --  discriminant on which it depends has changed: an object, or a
   --  component of such a name (possibly through the inline check of a
   --  discriminant-dependent component, see Inline_Discriminant_Check),
   --  indexed by static values only

   function Make_Variant_Check (Sel : Node_Id) return Node_Id;
   --  Sel is a selected component that needs a discriminant check and whose
   --  prefix can be evaluated again (Is_Reevaluable). Return the check
   --  [constraint_error when Check (Prefix (Sel)) "discriminant check
   --  failed"], built on a copy of the prefix as by Checks.Generate_
   --  Discriminant_Check.

   function Make_Variant_Rechecks (Ptr : Node_Id) return List_Id;
   --  Ptr is the name of the pointer of an optional object (P._p). Return
   --  the discriminant checks of the components of the name, from its root
   --  or from its innermost dereference, that depend on a discriminant that
   --  may change (see Needs_Variant_Recheck), outermost first; No_List if
   --  one of them cannot be built (its prefix cannot be evaluated again).

   function Needs_Variant_Recheck (Sel : Node_Id) return Boolean;
   --  True if Sel is a selected component of a component that depends on a
   --  discriminant (with a discriminant checking function) whose prefix
   --  has a subtype that is not constrained: the discriminant may change
   --  between the check of the component and its use (RM 3.7.2(4)).

   procedure Undo_Inline_Check (Sel : Node_Id);
   --  If Sel is a selected component C of an optional wrapper type made with
   --  an inline discriminant check (see Inline_Discriminant_Check) that is
   --  dereferenced (Sel._p.all), move the check back into the actions of the
   --  enclosing construct: the pointer is read where it is pinned, and the
   --  pin checks the discriminant again (see Pin_Dereference). The access
   --  check of the dereference would otherwise capture the pointer by
   --  renaming its component before the call.

   function Contains_Inline_Check (N : Node_Id) return Boolean;
   --  True if name N goes through the inline check of a discriminant-
   --  dependent component (see Inline_Discriminant_Check)

   function Has_Pin_Shape (D : Node_Id) return Boolean;
   --  True if the prefix of dereference D has the shape built by Pin_
   --  Dereference: (do Tmp : constant TNIR := P; ... Pin (Tmp.all'Address);
   --  ... in Tmp) (also a copy of a dereference pinned for a loop of an
   --  expression, see Pin_Iterator_Name, made after the pin)

   function Is_Known_Safe_Type (T : Entity_Id) return Boolean;
   --  True if T is one of the language-defined types with controlled parts
   --  whose operations (copy, finalization, equality, the subprograms of
   --  their packages) execute no user code: Unbounded_String and its wide
   --  variants, the wide sets and mappings of characters, big numbers.

   function Is_Inert_Type (T : Entity_Id) return Boolean;
   --  True if no operation of type T (a subtype) that code may apply to its
   --  values without naming a subprogram of the program (copy, assignment,
   --  finalization, equality, default initialization, membership, stream
   --  attributes, Put_Image and Image, conversion) can execute user code or
   --  release the value of an optional object. That is, T and its parts are:

   --    * elementary, other than access-to-subprogram types and access types
   --      with a user-defined storage pool; or

   --    * array or record types (not tagged, class-wide, interface, task or
   --      protected types, and without controlled or Finalizable parts or
   --      optional parts: Needs_Finalization is False), without a user-
   --      defined primitive equality, and whose components and discriminants
   --      have no default expression with a call that may execute user code
   --      (see Call_May_Run_User_Code); or

   --    * one of the language-defined types whose operations execute no user
   --      code (see Is_Known_Safe_Type);

   --  and neither T nor a part has a predicate, a type invariant, a Default_
   --  Initial_Condition, or a user-specified Put_Image, Read, Write, Input or
   --  Output attribute (also inherited). A private type is inert if its full
   --  view is. This is used for the actual types of instances of generic
   --  units of the library (see Is_Safe_Run_Time_Entity), and by Type_May_
   --  Run_User_Code.

   function Invariant_Value_Type (W : Entity_Id) return Entity_Id;
   --  The base type of the values of optional type W, whose invariants are to
   --  be checked: its full view for an incomplete type.

   function Is_Passed_By_Copy (F : Entity_Id) return Boolean;
   --  True if formal F is of mode in, of an elementary type, and is known to
   --  be passed by copy: its value is then read before the call, and no
   --  reference into the actual lives during the call. That is the case
   --  unless F is explicitly aliased (RM 6.2(3/3)), a mechanism other than
   --  by copy applies to it (pragma Export or Import with a mechanism, a
   --  threshold of C_Pass_By_Copy), its type is a by-reference type, the
   --  convention of its subprogram may pass it by reference (Fortran and
   --  COBOL pass numbers by reference; only Ada, C and the conventions of
   --  the C family are known to pass elementary in parameters by copy) or
   --  its size is not known to be at most two words (the ABI may pass large
   --  values by reference). This is the decision made by gigi (see
   --  Gigi.Decl.gnat_to_gnu_param), conservatively.

   function Is_Pinnable_Dereference (N : Node_Id) return Boolean;
   --  True if N is a dereference of a value of the access type of an optional
   --  wrapper, other than the prefix of an Address attribute (the address of
   --  a block, used as the key of the table of pins).

   function Is_Safe_Run_Time_Entity (E : Entity_Id) return Boolean;
   --  True if E, a subprogram or an object (whose value is a subprogram to
   --  call, or a storage pool), is declared in the run-time library and is
   --  known not to execute user code (see the body for the rules).

   function Is_Statement_Temporary (Obj : Node_Id; N : Node_Id) return Boolean;
   --  True if Obj is a name denoting an object whose value assignment
   --  statement N may move rather than copy, because nothing else uses it
   --  afterwards and it is finalized after N: an object created during the
   --  expansion of the right-hand side of N and finalized by the transient
   --  scope of N, i.e. the result object of a controlled function call
   --  (Rnn.all, Rnn being a reference to the result) or the temporary in
   --  which a controlled aggregate is built; or the variable that holds the
   --  source of the assignment that N replaces (see Capture_Assignment_
   --  Source), declared in the block that contains N and finalized by it.

   function Make_Block_Address (Ptr : Node_Id) return Node_Id;
   --  Return Ptr.all'Address, Ptr being an expression of the access type of
   --  an optional wrapper: the address of the block, key of the pin table.

   function Make_Component_Ref (Pref : Node_Id) return Node_Id;
   --  Return the selected component Pref._p, Pref being of a wrapper type

   function Make_Designated_Ref (Pref : Node_Id) return Node_Id;
   --  Return the dereference Pref._p.all, Pref being of a wrapper type

   function Make_Group_Pins
     (C_Typ    : Entity_Id;
      Full_Ref : Node_Id;
      Loc      : Source_Ptr) return List_Id;
   --  Return the statements that pin, on the group stack of the task (see
   --  System.Optional_Pins.Pin_Group), each block owned directly by
   --  Full_Ref, a name of type C_Typ (designated by an optional subcomponent
   --  of Ref that is not inside another block)

   function Make_Release_Check (Ptr : Node_Id) return Node_Id;
   --  Ptr is an expression without side effects of the access type of an
   --  optional wrapper, which designates a block about to be released or
   --  replaced explicitly. Return the statement that raises Program_Error if
   --  the block is pinned:
   --    if Pins_In_Use /= 0 and then Ptr /= null then
   --       Check_Release (Ptr.all'Address);
   --    end if;

   function Make_Unpin_Statements
     (Slot : Entity_Id;
      Ptr  : Entity_Id) return List_Id;
   --  Return the statements that remove the pin recorded in Slot, a variable
   --  of Ptr, the access type of an optional wrapper, if any, release the
   --  block if it was detached and this was its last pin, and set Slot to
   --  null (see Process_Pin_Region).

   procedure Pin_Dereference
     (D      : Node_Id;
      Slot   : Entity_Id;
      Repin  : Boolean;
      Shared : Boolean := False);
   --  Rewrite the prefix of dereference D (see Process_Pin_Region) so that it
   --  pins the block it designates, recording it in Slot, a variable of the
   --  access type initialized to null. If Repin is True, D may be evaluated
   --  more than once, possibly for different blocks (in a loop of the
   --  region): the previous pin of the slot is removed before a new one is
   --  taken. If Shared is True, the slot is shared with other dereferences
   --  of the same name, which designate the same block (it cannot be
   --  released or replaced while pinned): a block is pinned only if the
   --  slot is null; if the slot holds another block, the block of the
   --  first dereference has been released implicitly (detached, and the
   --  Program_Error raised then has been handled) or the name designates
   --  another object, while the reference that the first dereference made
   --  may still be live: Program_Error is raised, the pin is kept.

   function Pins_Enabled return Boolean;

   function Result_May_Refer (Call : Node_Id) return Boolean;
   --  True if the result of function call Call may designate a part of
   --  one of its actuals: the function has an aliased formal, or its result
   --  type is an access type or has a part of an access type (other than
   --  the access type of an optional wrapper, whose values are copied with
   --  the wrapper) or an access discriminant

   function Same_Name (A, B : Node_Id) return Boolean;
   --  True if A and B are the same name without side effects: the same
   --  object, the same components of the same name, the dereferences of the
   --  same name, the same static indexes of the same name
   --  True if pins and release checks are generated at this point: optional
   --  objects are used, the expander is active, the interference check is
   --  not suppressed, and the current subprogram is not one of those of the
   --  optional wrappers.

   function Wrapped_Type (Typ : Entity_Id) return Entity_Id;
   --  Return the type whose optional wrapper a null inclusion of Typ denotes:
   --  in an instance, for the subtype that renames the actual of a formal
   --  type (null or E, E a formal type), the actual, so that null or E in
   --  the instance and null or the actual outside of it denote the same
   --  type; otherwise Typ.

   function Wrapper_Scope (Decl : Node_Id) return Entity_Id;
   --  Return the scope in which the declarations of a new optional wrapper,
   --  inserted before declaration Decl, are to be analyzed: the current
   --  scope, unless it is a type (a record, protected, task or subprogram
   --  type whose declaration is being analyzed) or a subprogram or entry
   --  whose profile is being analyzed, in which case its enclosing scope.

   function Has_No_Side_Effects (N : Node_Id) return Boolean;
   --  N is an expression that has been analyzed (possibly preanalyzed), but
   --  not necessarily resolved. Return True if its evaluation calls no
   --  subprogram (other than predefined operators and value attributes), so
   --  that it cannot release or replace an optional object. Conservative:
   --  False for any call, parameterless call, overloaded node, allocator,
   --  aggregate, and every construct not known to be safe.

   type Name_Root is record
      Obj   : Entity_Id := Empty;
      --  The stand-alone object (variable or constant, not a formal or a
      --  renaming) of which the name denotes a part, or Empty if unknown
      --  (formal parameter, dereference of an access value, expression that
      --  is not a name).

      Deref : Boolean := False;
      --  True if the name goes through a dereference

      Fresh : Boolean := False;
      --  True if the name denotes the result of a function call (or a part
      --  of it), which is not part of any other object.
   end record;

   function Root_Of (N : Node_Id) return Name_Root;
   --  Return the root of name N, looking through renamings, conversions and
   --  qualifications.

   function Has_Default_Optional_Part
     (Typ  : Entity_Id;
      Attr : Attribute_Id) return Boolean;
   --  True if Typ is an optional wrapper type (for a scalar optional, only if
   --  Attr is a stream attribute), or a record or array type with a component
   --  for which Has_Default_Optional_Part holds, unless image or
   --  stream attribute Attr (whose implementation calls itself recursively
   --  on the components) is specified for Typ.

   function Is_Risky_Actual (A : Node_Id; F : Entity_Id) return Boolean;
   --  True if actual A for formal F is a name that goes through the
   --  dereference of an optional object, and is passed for an out or in out
   --  formal or by reference (the name is then evaluated before the call).

   function Optional_Deref_Owner (D : Node_Id) return Node_Id;
   --  If D is the dereference P._p.all of the value of optional object P,
   --  possibly after the removal of the side effects of P._p by a check,
   --  return P, otherwise Empty.

   function Type_May_Run_User_Code
     (Typ : Entity_Id;
      Op  : User_Code_Op) return Boolean;
   --  True if operation Op of type Typ may execute user code: a user-defined
   --  Adjust or Finalize of a controlled part, the finalization of a task or
   --  protected part, or a user-defined primitive "=" of a record part,
   --  looking through optional wrappers (into their designated types) and
   --  composite types. Conservatively True when the type is not known.

   procedure Recheck_Optional_Dereferences (N : Node_Id);
   --  Apply again the access checks of the dereferences of optional objects
   --  in expression N, outermost first: the checks inserted when N was
   --  analyzed or resolved have been followed by actions that may release
   --  or replace these objects.

   Component_Name : Name_Id := No_Name;
   --  Cache for Wrapper_Component_Name

   Volatile_Copies : Elist_Id := No_Elist;
   --  Triples of a variable made by Capture_Volatile_Actual, the entity of the
   --  volatile object it is a copy of, and an expression with actions whose
   --  actions are the checks to be made before the variable is copied back

   Copy_In_Renamings : Elist_Id := No_Elist;
   --  The renamings noted by Note_Copy_In_Renaming

   Loop_Renamings : Elist_Id := No_Elist;
   Loop_Unpins    : Elist_Id := No_Elist;
   Loop_Firsts    : Elist_Id := No_Elist;
   --  For each renaming made for the iterator specification of a loop whose
   --  blocks remain pinned during the loop (see Process_Pin_Region), at the
   --  same position: a block statement whose statements remove the pins
   --  (used as a holder of the list), and the first declaration made for
   --  the pins (see Wrap_Pinned_Loop).

   Declaration_Slots  : Elist_Id := No_Elist;
   Declaration_Scopes : Elist_Id := No_Elist;
   Declaration_Guards : Elist_Id := No_Elist;
   --  The objects that hold the pins of declarations, to be cleaned up by
   --  the enclosing scope if it is left by an exception (see Process_Pin_
   --  Region and Declaration_Pin_Cleanups), and at the same position, the
   --  entity of that scope, or Empty if it is the scope of the object, and
   --  the Boolean variable that is set when the object has been elaborated,
   --  or Empty if it is elaborated before anything else in the scope

   Null_Inclusions_Used : Boolean := False;
   --  Set when a null inclusion is processed in the current compilation (in
   --  the main unit or in a unit it depends on): checks that are needed only
   --  for programs that use optional objects are skipped otherwise.

   Bypassed_Subtypes : Elist_Id := No_Elist;
   --  The subtypes S of null or V for which "not null S" or "S range A .. B"
   --  has been analyzed as a subtype of V: a predicate given to S later by a
   --  pragma would be lost.

   Split_Value_Type : Entity_Id := Empty;
   --  The type of the values of a type that includes null, while it is being
   --  declared by Split_Optional_Type_Declaration.

   type Derivation is record
      Parent_Type  : Entity_Id;
      Derived_Type : Entity_Id;
      Begun        : Boolean;
   end record;

   package Derivations is new Table.Table
     (Table_Component_Type => Derivation,
      Table_Index_Type     => Nat,
      Table_Low_Bound      => 1,
      Table_Initial        => 20,
      Table_Increment      => 100,
      Table_Name           => "Optional_Objects.Derivations");
   --  The deferred derivations (see Defer_Derivation). Begun is set by Begin_
   --  Deferred_Derivation. The entries are kept, since the subprograms of a
   --  type may also be derived later (see Sem_Ch7.Declare_Inherited_Private_
   --  Subprograms).

   function First_Subtype_Wrapper (Typ : Entity_Id) return Entity_Id;
   --  Return the optional wrapper of the first subtype of Typ, i.e. the base
   --  type of null or Typ, or Empty if it has none.

   function Heap_Restriction return String;
   --  A boxed wrapper needs finalization and heap storage. If this is not
   --  allowed here, return the end of the message "null inclusion ...",
   --  otherwise the null string.

   function Is_Derived_From_Subtype (D, S : Entity_Id) return Boolean;
   --  D and S are scalar subtypes. True if D is S, or a subtype or type
   --  derived from it, directly or not, and not through a base type (S'Base):
   --  each value of D then belongs to S.

   function In_Predicate_Function
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean;
   --  True if expression N belongs to the predicate function of Typ, or to the
   --  aspect it is made from.

   procedure Check_Boxed_Actual_Subtype (Actual : Node_Id; Formal : Entity_Id);
   --  Report the cases in which the value of Actual, of a type null or S held
   --  in a block, cannot be checked against the subtype of Formal, or the
   --  reverse: an inherited subprogram, or a parameter of an entry.

   function Is_Other_Composite_Subtype (Typ : Entity_Id) return Boolean;
   --  True if Typ is a composite subtype other than the first subtype of its
   --  type: null or Typ is then a subtype of the wrapper of the latter.

   function Has_Others_Choice (N : Node_Id; Dims : Pos) return Boolean;
   --  True if N is an aggregate of an array type with Dims dimensions that has
   --  an others choice in one of them.

   function Make_Boxed_Aggregate
     (S   : Entity_Id;
      Val : Node_Id) return Node_Id;
   --  Return (_p => new S'(Val)), S being a subtype of the designated type of
   --  a boxed wrapper.

   procedure Apply_Boxed_Subtype_Check
     (N          : Node_Id;
      Typ        : Entity_Id;
      No_Sliding : Boolean);
   --  Apply_Optional_Subtype_Check for a boxed optional: Typ is null or S, S
   --  being a composite subtype.

   function Is_Null_Actual (N : Node_Id) return Boolean;
   --  True if N, an actual of an optional type, is the literal null, possibly
   --  qualified or converted.

   function Make_Value_Checks
     (Ref             : Node_Id;
      S               : Entity_Id;
      Check_Range     : Boolean;
      Check_Predicate : Boolean) return List_Id;
   --  Ref is a name of an optional wrapper type whose value may be of another
   --  type than S, with the same representation. Return the statements that
   --  check, if it is not null, that the value belongs to the range of S (a
   --  scalar subtype) and satisfies the predicate of S. Copies of Ref are
   --  used.

   procedure Rename_Current_Instance (N : Node_Id; T, V : Entity_Id);
   --  N is an aspect expression or a pragma, not analyzed, that concerns the
   --  values of T, a type declared with a null inclusion in the current scope.
   --  Replace the name of T, which denotes a value in a predicate, by that of
   --  V, the type of the values. (Its entity is set, as V is not always made
   --  visible again when the expression is analyzed at the freeze point.)

   function Representation_Difference (W1, W2 : Entity_Id) return String;
   --  W1 and W2 are the optional wrappers of a derived type and of one of its
   --  ancestors, which are frozen. Return the null string if an object of one
   --  of them can be seen as an object of the other, otherwise the reason, in
   --  which the first & stands for the derived type, the second for the
   --  ancestor.

   function Value_Range_Check_Needed
     (D : Entity_Id;
      P : Entity_Id) return Boolean;
   --  D is a scalar type derived from P, directly or not. True unless the
   --  values of P are known to be in the range of D.

   function Called_Subprogram (Subp : Entity_Id) return Entity_Id;
   --  If Subp is an inherited subprogram, or a renaming of one, return the
   --  subprogram that is called for it, otherwise Empty.

   --  What the interference check has decided for each dereference of a
   --  value of the access type of an optional wrapper that has been
   --  expanded in the compilation (see Establish_Pin_Region and Process_Pin_
   --  Region), keyed by the node of the dereference. The verifier (see
   --  Verify_Pins) judges every such dereference of the final tree: it
   --  trusts the recorded elisions whose argument is local to the
   --  dereference, checks the pins, and judges itself the dereferences that
   --  have no entry (copies made by the expander), that were expanded with
   --  no region, or for which no pin was needed because the region had no
   --  call that may execute user code.

   type Deref_State is
     (Unrecorded,
      --  No decision recorded (also: the dereference has been seen by the
      --  scan of a region, which has not decided anything yet)

      Unregioned,
      --  Expanded with the check enabled, but no region could be established
      --  for it at that point (see Establish_Pin_Region): a region may still
      --  be established for the construct that contains it, when it is
      --  expanded (see Establish_Deferred_Pin_Region); otherwise the verifier
      --  judges it.

      Pinned,
      --  Pinned (see Pin_Dereference and Process_Pin_Region.Hoist_Pin)

      Elided_E1,
      --  No pin: the region has no call that may execute user code. The
      --  verifier checks this again itself.

      Elided_E2,
      --  No pin: read by value for the only call of the region (an actual
      --  passed by copy, see Is_Read_By_Value). The verifier checks again
      --  that its window has at most one call that may execute user code.

      Elided_Copy_In,
      --  No pin: copy in of an actual passed by copy (see In_Copy_In)

      Elided_E5,
      --  No pin: in an operand sequenced before the rest of the construct
      --  (see In_Sequenced_Operand)

      Elided_Null_Check,
      --  No pin: in the access check of a dereference, which is made again
      --  by the pinned dereferences (see In_Null_Check)

      Elided_Fresh,
      --  No pin: the block is owned by a function result or another
      --  temporary of the region (see Is_Fresh_Root)

      Elided_Facts,
      --  No pin: a fact (a check, a bound) of a region whose other
      --  dereferences are all elided

      Suppressed);
      --  Expanded with the interference check suppressed

   type Deref_Info is record
      State : Deref_State;
      Slot  : Entity_Id;
      --  The object that holds the pin, for a pinned dereference
   end record;

   No_Deref_Info : constant Deref_Info := (Unrecorded, Empty);

   type Deref_Header is range 0 .. 4095;

   function Deref_Hash (N : Node_Id) return Deref_Header is
     (Deref_Header (N mod 4096));

   package Deref_States is new GNAT.HTable.Simple_HTable
     (Header_Num => Deref_Header,
      Element    => Deref_Info,
      No_Element => No_Deref_Info,
      Key        => Node_Id,
      Hash       => Deref_Hash,
      Equal      => "=");

   Unregioned_Count : Nat := 0;
   --  Number of dereferences whose state is Unregioned

   type Reach_Count is range 0 .. 3;

   package Reach_Counts is new Table.Table
     (Table_Component_Type => Reach_Count,
      Table_Index_Type     => Node_Id,
      Table_Low_Bound      => First_Node_Id,
      Table_Initial        => 10_000,
      Table_Increment      => 100,
      Table_Name           => "Optional_Objects.Reach_Counts");
   --  The number of times (at most 3) each node has been reached by the
   --  traversal of the current unit made by the verifier (see Verify_Pins)

   procedure Set_Deref_State
     (D     : Node_Id;
      State : Deref_State;
      Slot  : Entity_Id := Empty);
   --  Record State (and Slot) for dereference D, keeping Unregioned_Count
   --  up to date

   function Is_User_Code_Node (Nod : Node_Id) return Boolean;
   --  True if node Nod is a call that may execute user code (see Call_May_
   --  Run_User_Code), a user-defined operator that has not been rewritten as
   --  a call, or an allocator with a user-defined storage pool. This is the
   --  classification used by the regions (Process_Pin_Region, Has_User_Code_
   --  Call) and by the verifier (Verify_Pins).

   function Transient_Scope_Open return Boolean;
   --  True if a transient scope is open within the innermost enclosing
   --  package or subprogram (it then services the construct being analyzed,
   --  see Exp_Ch7.Establish_Transient_Scope)

   function Contains_Unregioned (N : Node_Id) return Boolean;
   --  True if N contains a dereference whose state is Unregioned

   ---------------------------------
   -- Allocator_May_Run_User_Code --
   ---------------------------------

   function Allocator_May_Run_User_Code (N : Node_Id) return Boolean is
      Pool : Entity_Id;

   begin
      if No (Etype (N)) or else not Is_Access_Type (Etype (N)) then
         return False;
      end if;

      Pool := Associated_Storage_Pool (Root_Type (Base_Type (Etype (N))));

      return Present (Pool) and then not Is_Safe_Run_Time_Entity (Pool);
   end Allocator_May_Run_User_Code;

   -----------------------------
   -- Add_Optional_Use_Clause --
   -----------------------------

   procedure Add_Optional_Use_Clause (N : Node_Id) is
      Mark : constant Node_Id    := Subtype_Mark (N);
      T    : constant Entity_Id  := Entity (Mark);
      Next_N   : Node_Id;
      New_Mark : Node_Id;
      Other    : Entity_Id;

   begin
      if not Null_Inclusions_Used
        or else not Comes_From_Source (N)
        or else not Is_Type (T)
        or else Is_Generic_Actual_Type (T)
      then
         return;

      --  The type of null or V is V for the user

      elsif Is_Inline_Optional (T) then
         Other := Base_Type (Optional_Value_Type (T));

      --  not null T, for a type T declared with a null inclusion

      else
         Other := Declared_Optional_Type (T);
      end if;

      if No (Other) or else Other = Any_Type then
         return;
      end if;

      --  The formals of a generic unit are matched one by one with those of
      --  its instances.

      if Nkind (Parent (N)) in N_Generic_Declaration
        and then List_Containing (N) =
                   Generic_Formal_Declarations (Parent (N))
      then
         if Present (Declared_Optional_Type (T)) then
            Error_Msg_N
              ("use type clause is not yet supported in a generic formal part "
               & "for a type that includes null", Mark);
         end if;

         return;
      end if;

      --  N may be analyzed again, for example with the body of a package

      Next_N := Next (N);

      if Nkind (Next_N) = N_Use_Type_Clause
        and then not Comes_From_Source (Next_N)
        and then Is_Entity_Name (Subtype_Mark (Next_N))
        and then Entity (Subtype_Mark (Next_N)) = Other
      then
         return;
      end if;

      New_Mark := New_Copy_Tree (Mark);
      Set_Entity (New_Mark, Other);
      Set_Etype  (New_Mark, Other);
      Insert_After (N,
        Make_Use_Type_Clause (Sloc (N),
          Subtype_Mark => New_Mark,
          All_Present  => All_Present (N)));
   end Add_Optional_Use_Clause;

   ----------------------------
   -- Analyze_Move_Attribute --
   ----------------------------

   function Analyze_Move_Attribute (N : Node_Id) return Boolean is
      P   : constant Node_Id   := Prefix (N);
      Typ : constant Entity_Id := Etype (P);

      function In_Assignment_Context return Boolean;
      --  True if N is the value of an assignment context (AI22-0164-3,
      --  legality rules of Move, see the spec), looking through qualified
      --  expressions and the dependent expressions of conditional
      --  expressions. A context built by the compiler (a copy of a default
      --  expression) is accepted: its source was checked.

      ---------------------------
      -- In_Assignment_Context --
      ---------------------------

      function In_Assignment_Context return Boolean is
         Ctx : Node_Id := N;
         Par : Node_Id := Parent (N);

      begin
         loop
            case Nkind (Par) is
               when N_Qualified_Expression =>
                  null;

               --  A dependent expression, not the condition

               when N_If_Expression =>
                  exit when Ctx = First (Expressions (Par));

               --  The expression of an alternative: continue from the case
               --  expression (the selector is not an alternative)

               when N_Case_Expression_Alternative =>
                  Par := Parent (Par);

               when others =>
                  exit;
            end case;

            Ctx := Par;
            Par := Parent (Par);
         end loop;

         if No (Par) then
            return False;

         elsif not Comes_From_Source (Par) then
            return True;
         end if;

         case Nkind (Par) is
            when N_Assignment_Statement
               | N_Component_Association
               | N_Component_Declaration
               | N_Expression_Function
               | N_Iterated_Component_Association
               | N_Object_Declaration
               | N_Parameter_Specification
               | N_Simple_Return_Statement
            =>
               return Ctx = Expression (Par);

            when N_Aggregate =>
               return Is_List_Member (Ctx)
                 and then List_Containing (Ctx) = Expressions (Par);

            when N_Extension_Aggregate =>
               return Ctx = Ancestor_Part (Par)
                 or else (Is_List_Member (Ctx)
                           and then List_Containing (Ctx) = Expressions (Par));

            when N_Parameter_Association =>
               return Ctx = Explicit_Actual_Parameter (Par);

            --  (a default actual is analyzed before it is inserted in the
            --  list of actuals)

            when N_Entry_Call_Statement
               | N_Function_Call
               | N_Procedure_Call_Statement
            =>
               return Ctx /= Name (Par);

            when N_Generic_Association =>
               return Ctx = Explicit_Generic_Actual_Parameter (Par);

            when others =>
               return False;
         end case;
      end In_Assignment_Context;

   --  Start of processing for Analyze_Move_Attribute

   begin
      Error_Msg_Name_1 := Name_Move;

      if No (Typ) or else Typ = Any_Type then
         return False;

      elsif not Is_Variable (P) then
         Error_Msg_N ("prefix of attribute % must be a variable", P);
         return False;

      elsif Is_Inline_Optional (Base_Type (Typ)) then
         Error_Msg_N
           ("attribute % is not yet supported for optional scalar objects",
            N);
         return False;

      elsif not Is_Optional_Wrapper (Base_Type (Typ)) then
         if Is_Composite_Type (Typ) then
            Error_Msg_N
              ("attribute % of an object that is not optional is not yet "
               & "supported", N);
         else
            Error_Msg_N
              ("prefix of attribute % must be of an optional or composite "
               & "subtype", P);
         end if;

         return False;

      --  As for an actual of mode in out (see Check_Optional_Actuals)

      elsif Is_Dependent_Component_Of_Mutable_Object (P) then
         Error_Msg_N
           ("prefix of attribute % is a component depending on a "
            & "discriminant of a mutable object", P);
         Error_Msg_N
           ("\declare the object with a discriminant constraint", P);
         return False;

      elsif not In_Assignment_Context then
         Error_Msg_N
           ("attribute % must be the value of an assignment, a "
            & "declaration, an aggregate component, an actual parameter of "
            & "mode in or a return statement", N);
         return False;
      end if;

      Note_Possible_Modification (P, Sure => True);
      Set_Etype (N, Typ);
      return True;
   end Analyze_Move_Attribute;

   -------------------------------
   -- Apply_Boxed_Subtype_Check --
   -------------------------------

   procedure Apply_Boxed_Subtype_Check
     (N          : Node_Id;
      Typ        : Entity_Id;
      No_Sliding : Boolean)
   is
      Loc : constant Source_Ptr := Sloc (N);
      S   : constant Entity_Id  := Optional_Scalar_Subtype (Typ);

      Asn : Node_Id;
      Src : Entity_Id;
      Tmp : Entity_Id;

      function Has_Value return Node_Id is
        (Make_Op_Ne (Loc,
           Left_Opnd  => Make_Component_Ref (New_Occurrence_Of (Src, Loc)),
           Right_Opnd => Make_Null (Loc)));
      --  Src._p /= null

      function Value return Node_Id is
        (Make_Designated_Ref (New_Occurrence_Of (Src, Loc)));
      --  Src._p.all

   --  Start of processing for Apply_Boxed_Subtype_Check

   begin
      if not Is_Constrained (S) then
         return;
      end if;

      Capture_Boxed_Value (N);
      Src := Entity (N);

      --  For an array in a qualified expression, the bounds are compared.
      --  Generate:
      --    [constraint_error when Src._p /= null and then Src._p.all not in S]

      if No_Sliding and then Is_Array_Type (S) then
         Insert_Action (N,
           Make_Raise_Constraint_Error (Loc,
             Condition =>
               Make_And_Then (Loc,
                 Left_Opnd  => Has_Value,
                 Right_Opnd =>
                   Make_Not_In (Loc,
                     Left_Opnd  => Value,
                     Right_Opnd => New_Occurrence_Of (S, Loc))),
             Reason    => CE_Range_Check_Failed));
         return;
      end if;

      --  Otherwise an array is converted to S, which checks its length and
      --  gives it the bounds of S. The qualified expression checks the
      --  discriminants of a record (not the conversion, for a tagged type).
      --  Generate:

      --    Tmp : Typ;
      --    if Src._p /= null then
      --       Tmp._p := new S'(S (Src._p.all));    --  or new S'(Src._p.all)
      --    end if;

      --  and replace N by Tmp

      Tmp := Make_Temporary (Loc, 'S');
      Asn :=
        Make_Assignment_Statement (Loc,
          Name       => Make_Component_Ref (New_Occurrence_Of (Tmp, Loc)),
          Expression =>
            Make_Allocator (Loc,
              Expression =>
                Make_Qualified_Expression (Loc,
                  Subtype_Mark => New_Occurrence_Of (S, Loc),
                  Expression   =>
                    (if Is_Array_Type (S) then
                       Make_Type_Conversion (Loc,
                         Subtype_Mark => New_Occurrence_Of (S, Loc),
                         Expression   => Value)
                     else Value))));
      Set_Assignment_OK (Name (Asn));

      Insert_Boxed_Temporary (N, Tmp, Typ, Empty);
      Insert_Action (N,
        Make_If_Statement (Loc,
          Condition       => Has_Value,
          Then_Statements => New_List (Asn)));

      --  A copy that outlives the evaluation of N is not needed anymore

      if Ekind (Src) = E_Variable then
         Insert_Action (N,
           Make_Assignment_Statement (Loc,
             Name       => New_Occurrence_Of (Src, Loc),
             Expression => Make_Null (Loc)));
      end if;

      Rewrite (N, New_Occurrence_Of (Tmp, Loc));
      Analyze_And_Resolve (N, Typ);
   end Apply_Boxed_Subtype_Check;

   ----------------------------------
   -- Apply_Optional_Subtype_Check --
   ----------------------------------

   procedure Apply_Optional_Subtype_Check
     (N          : Node_Id;
      Typ        : Entity_Id;
      No_Sliding : Boolean := False)
   is
      Pred : Boolean;
      Ref  : Node_Id;

   begin
      if No (Optional_Scalar_Subtype (Typ))
        or else not Expander_Active
        or else Inside_A_Generic
        or else No (Etype (N))
        or else not Is_Optional_Type (Etype (N))
        or else Known_In_Optional_Subtype (N, Typ)

        --  The dependent expressions of N will be checked one by one, when
        --  its expansion is resumed

        or else Is_Delayed_Conditional_Expression (N)
      then
         return;

      elsif Is_Optional_Wrapper (Typ) then
         Apply_Boxed_Subtype_Check (N, Typ, No_Sliding);
         return;
      end if;

      --  The predicate function of S is built when S is frozen

      Freeze_Before (N, Optional_Scalar_Subtype (Typ));

      --  The predicate is evaluated once. The range is checked again even if
      --  N converts a value of S: the back end removes a useless check, and
      --  the value may be out of range if checks were suppressed.

      Pred := Predicate_Enabled (Optional_Scalar_Subtype (Typ))
        and then not Is_Converted_From_Subtype (N, Typ);

      if not Range_Check_Needed (Typ) and then not Pred then
         return;
      end if;

      --  N is evaluated once, for the checks and as the value. The subtype
      --  that N got from its context is not known to hold yet: a copy must
      --  not be declared with it, as it would then be checked itself. An
      --  entity (a formal of mode out) is not copied, and keeps its subtype.

      if not Is_Entity_Name (N)
        and then not Known_In_Optional_Subtype (N, Etype (N))
      then
         Set_Etype (N, Base_Type (Typ));
      end if;

      if Is_Volatile_Optional (N) then
         Capture_Optional_Operand (N);
         Ref := New_Copy_Tree (N);
      else
         Ref := Duplicate_Subexpr (N);
      end if;

      --  Predicate_Check_In_Scope wants an expression from source in an
      --  initialization procedure. An optional object is only assigned there
      --  the default expression of a component, possibly rewritten.

      Set_Comes_From_Source (Ref, True);
      Insert_Actions (N,
        Make_Optional_Subtype_Checks (Ref, Typ, Predicate => Pred));
   end Apply_Optional_Subtype_Check;

   -------------------------------
   -- Begin_Deferred_Derivation --
   -------------------------------

   function Begin_Deferred_Derivation (Derived_Type : Entity_Id)
     return Entity_Id
   is
      Typ : constant Entity_Id :=
        (if Is_Inline_Optional (Derived_Type)
         then Optional_Value_Type (Derived_Type)
         else Derived_Type);
      W   : Entity_Id;

   begin
      --  The optional type of the type of the values is not declared yet

      if Derived_Type = Split_Value_Type then
         return Empty;
      end if;

      for J in reverse 1 .. Derivations.Last loop
         if Derivations.Table (J).Derived_Type = Typ
           and then not Derivations.Table (J).Begun
         then
            W := Existing_Wrapper (Typ);

            if No (W) then
               W := Build_Adjacent_Wrapper (Typ, Parent (Typ));
            end if;

            --  An object of the wrapper is seen by the subprograms of the
            --  parent type as an object of the wrapper of that type, a type
            --  that the back end does not know to be related. It must not
            --  assume that they are different objects, for example when a call
            --  is inlined.

            Set_Universal_Aliasing (W);

            if not Is_Inline_Optional (W) then
               Set_Universal_Aliasing (Optional_Access_Type (W));
            end if;

            Derivations.Table (J).Begun := True;
            return Derivations.Table (J).Parent_Type;
         end if;
      end loop;

      return Empty;
   end Begin_Deferred_Derivation;

   ------------------
   -- Bodies_Built --
   ------------------

   function Bodies_Built (W : Entity_Id) return Boolean is
   begin
      return
        Present
          (Corresponding_Body
            (Unit_Declaration_Node (Optional_Wrapper_Adjust (W))));
   end Bodies_Built;

   ----------------------------
   -- Build_Adjacent_Wrapper --
   ----------------------------

   --  If Typ is not frozen, the wrapper is declared just after it. Its bodies
   --  are built when Typ is frozen (see Build_Pending_Wrapper_Bodies), and it
   --  is frozen by its first use or at the end of the declarative part, as
   --  any other type declared there.

   --  If Typ is frozen, its region may have been completely analyzed (the
   --  spec of the main unit, when the null inclusion is in its body, in a
   --  unit used by its body, or in the body of an instance), and the wrapper
   --  may be used anywhere after the freeze node of Typ, in particular by
   --  the body of an instance that precedes the null inclusion in the tree.
   --  So the wrapper is declared, frozen and gets its bodies at the end of
   --  the freeze actions of Typ, next to the type support subprograms of
   --  Typ, which its own ones call.

   function Build_Adjacent_Wrapper
     (Typ : Entity_Id;
      Ind : Node_Id) return Entity_Id
   is
      Scop     : constant Entity_Id := Scope (Typ);
      Was_Open : constant Boolean   := In_Open_Scopes (Scop);
      Last_E   : constant Entity_Id := Last_Entity (Scop);
      Templ    : constant Boolean   := Is_Template_Entity (Typ);
      Frozen   : constant Boolean   :=
        not Templ and then Is_Fully_Frozen (Typ);

      Loc : constant Source_Ptr :=
        (if Frozen or else Templ then Sloc (Typ) else Sloc (Ind));
      --  An error detected when a private type is completed is posted at the
      --  first null inclusion (see Complete_Optional_Wrapper). Otherwise the
      --  null inclusion may be in another unit, but not the wrapper.

      procedure Move_Entities;
      --  Move the entities declared after Last_E just after Typ in the list
      --  of the entities of Scop: they belong to the visible part of a
      --  package if Typ does (use clauses, and the end of the scope of the
      --  package, only deal with the entities of the part they expect).

      -------------------
      -- Move_Entities --
      -------------------

      procedure Move_Entities is
         First_New : constant Entity_Id := Next_Entity (Last_E);
         Last_New  : constant Entity_Id := Last_Entity (Scop);
         E         : Entity_Id := First_New;

      begin
         if No (First_New) then
            return;
         end if;

         --  The region is not being analyzed: nothing would make the
         --  entities invisible at its end.

         if not Was_Open then
            while Present (E) loop
               Set_Is_Immediately_Visible (E, False);
               Next_Entity (E);
            end loop;
         end if;

         if Typ /= Last_E then
            Link_Entities (Last_E, Empty);
            Link_Entities (Last_New, Next_Entity (Typ));
            Link_Entities (Typ, First_New);
            Set_Last_Entity (Scop, Last_E);
         end if;
      end Move_Entities;

      --  Local variables

      Saved_Ghost_Config : constant Ghost_Config_Type := Ghost_Config;
      S_Expander_Active  : constant Boolean           := Expander_Active;
      S_Full_Analysis    : constant Boolean           := Full_Analysis;
      S_In_Spec_Expr     : constant Boolean           := In_Spec_Expression;
      S_Inside_A_Generic : constant Boolean           := Inside_A_Generic;

      Anchor : constant Node_Id := Make_Null_Statement (Loc);
      Pushed : constant Boolean := Scop /= Current_Scope;
      FN     : Node_Id          := Freeze_Node (Typ);
      L      : List_Id;
      W      : Entity_Id;

   --  Start of processing for Build_Adjacent_Wrapper

   begin
      --  The wrapper is shared by all the null inclusions of Typ, so it gets
      --  the Ghost mode of Typ, not that of the null inclusion

      Set_Ghost_Mode (Typ);

      --  It is analyzed as if it had been written next to Typ: without code
      --  in a template, otherwise with its code, whatever the context of the
      --  null inclusion.

      Expander_Active    := Operating_Mode = Generate_Code and then not Templ;
      Full_Analysis      := True;
      In_Spec_Expression := False;
      Inside_A_Generic   := Templ;

      --  The freeze node of a private type may be that of its full view

      if Frozen
        and then (No (FN) or else Nkind (FN) /= N_Freeze_Entity)
        and then Is_Private_Type (Typ)
        and then Present (Full_View (Typ))
      then
         FN := Freeze_Node (Full_View (Typ));
      end if;

      if Frozen
        and then Expander_Active
        and then Present (FN)
        and then Nkind (FN) = N_Freeze_Entity
        and then Is_List_Member (FN)
      then
         if No (Actions (FN)) then
            Set_Actions (FN, New_List);
         end if;

         Append_To (Actions (FN), Anchor);

      else
         Insert_After (Parent (Typ), Anchor);
      end if;

      if Pushed then
         Push_Scope (Scop);
      end if;

      W :=
        Build_Wrapper
          (Typ    => Typ,
           Desig  => Typ,
           Decl   => Anchor,
           Loc    => Loc,
           Shared => True);

      if Frozen and then Expander_Active then
         L := Freeze_Entity (W, Anchor);

         if Present (L) then
            Insert_List_Before_And_Analyze (Anchor, L);
         end if;

         --  An inline wrapper has no subprograms

         if not Is_Inline_Optional (W) then
            Insert_List_Before_And_Analyze (Anchor, Make_Wrapper_Bodies (W));
         end if;
      end if;

      if Frozen or else not Was_Open then
         Move_Entities;
      end if;

      if Pushed then
         Pop_Scope;
      end if;

      Remove (Anchor);
      Restore_Ghost_Region (Saved_Ghost_Config);

      Expander_Active    := S_Expander_Active;
      Full_Analysis      := S_Full_Analysis;
      In_Spec_Expression := S_In_Spec_Expr;
      Inside_A_Generic   := S_Inside_A_Generic;

      return W;
   end Build_Adjacent_Wrapper;

   ---------------------------
   -- Build_Foreign_Wrapper --
   ---------------------------

   --  The type T of a null inclusion may be declared in another unit than
   --  the null inclusion: a library package (child units and instances
   --  included) or Standard (null or String). The unit of T has been
   --  compiled without the wrapper, and several units of the program may
   --  need it (null or P.T in the spec of A, in the spec of C and in the
   --  body of B). Within a compilation, there is a single wrapper of T: the
   --  first null inclusion of T declares it, and it is recorded on T for the
   --  others (in the main unit and in all the units it depends on), so that
   --  "null or P.T" denotes the same type in the spec of A, in the spec of
   --  C and in B (assignment, parameters, conformance of a body with its
   --  declaration in another compilation unit).

   --  The wrapper is declared at library level in the main unit, in the
   --  declarations of its auxiliary node (with scope Standard), whichever
   --  unit contains the null inclusion, together with the bodies of its
   --  subprograms, with names derived from the expanded name of T (P.T gives
   --  standard__p__tNIU, standard__p__tNIUA...; the upper case letters cannot
   --  occur in the external names of user entities, and P's own wrapper of T
   --  is p__tNI), and its subprograms (including the type support
   --  subprograms of the wrapper, its init proc) are marked Is_Link_Once, as
   --  the structural instances of generic units are (see Sem_Ch12.Mark_Link_
   --  Once): every compilation that uses null or P.T, directly or through a
   --  unit it depends on, defines the same subprograms under the same names,
   --  and the linker keeps one copy of each. Their bodies only depend on T
   --  (deep copy, release, equality and move of a value of T, with the pins
   --  of the interference check, which are always generated), so the copies
   --  are equivalent. Every object file that refers to them also defines
   --  them, so there is no undefined reference whatever the order in which
   --  the units are analyzed (a wrapper declared in the spec of a unit that
   --  depends on another one would not have this property: the first unit
   --  that declares it differs between compilations, and the unit whose
   --  compilation declares it may not be the one whose object defines it).
   --  The type itself has no external name of its own; the layout (one
   --  pointer) is the same in every compilation, so values of null or P.T
   --  are passed between units compiled separately.

   --  A unit P whose spec contains a null inclusion of its own type T
   --  declares the wrapper of T there (see Build_Adjacent_Wrapper), provides
   --  it to the other units, which reuse it (it is declared whenever P is
   --  analyzed), and no foreign wrapper of T is made then. If the first null
   --  inclusion of T is elsewhere, the compilation of P has a wrapper p__tNI
   --  that the other units do not see: they use their own p__tNIU.

   function Build_Foreign_Wrapper (Typ : Entity_Id) return Entity_Id is
      function Depends_On (CU, Target : Node_Id) return Boolean;
      --  True if compilation unit CU is Target or depends semantically on it

      function Host_Unit return Node_Id;
      --  Return the compilation unit node that gets the declarations: that of
      --  the main unit, or of its spec if it is a body with a separate spec.
      --  The back end translates the spec first, starting with the
      --  declarations of its auxiliary node, before any use of the wrapper
      --  (which may be in an instance declared in the spec). But if the unit
      --  of Typ depends on that spec (it is a child of the main unit, or is
      --  only named by its body), Typ may need the declarations of the spec,
      --  which cannot use the wrapper: the body gets it.

      ----------------
      -- Depends_On --
      ----------------

      function Depends_On (CU, Target : Node_Id) return Boolean is
         Seen : Elist_Id := New_Elmt_List;

         function Search (U : Node_Id) return Boolean;
         --  Depends_On for U, skipping the units that are in Seen

         ------------
         -- Search --
         ------------

         function Search (U : Node_Id) return Boolean is
            Item : Node_Id;

         begin
            if No (U) or else Contains (Seen, U) then
               return False;
            elsif U = Target then
               return True;
            end if;

            Append_Elmt (U, Seen);

            Item := First (Context_Items (U));
            while Present (Item) loop
               if Nkind (Item) = N_With_Clause
                 and then not Limited_Present (Item)
                 and then Search (Withed_Lib_Unit (Item))
               then
                  return True;
               end if;

               Next (Item);
            end loop;

            --  The spec of a body, the parent of a child unit

            if Nkind (Unit (U)) in N_Package_Body | N_Subprogram_Body
              and then Spec_Lib_Unit (U) /= U
              and then Search (Spec_Lib_Unit (U))
            then
               return True;
            end if;

            return Nkind (Unit (U)) not in N_Package_Body | N_Subunit
              and then Present (Parent_Spec (Unit (U)))
              and then Search (Parent (Parent_Spec (Unit (U))));
         end Search;

      --  Start of processing for Depends_On

      begin
         return Search (CU);
      end Depends_On;

      ---------------
      -- Host_Unit --
      ---------------

      function Host_Unit return Node_Id is
         CU : constant Node_Id := Cunit (Main_Unit);
      begin
         if (Nkind (Unit (CU)) = N_Package_Body
              or else (Nkind (Unit (CU)) = N_Subprogram_Body
                        and then not Acts_As_Spec (CU)))
           and then Present (Spec_Lib_Unit (CU))
           and then (Sloc (Typ) <= Standard_Location
                      or else not Depends_On
                                    (Cunit (Get_Top_Level_Code_Unit (Typ)),
                                     Spec_Lib_Unit (CU)))
         then
            return Spec_Lib_Unit (CU);
         else
            return CU;
         end if;
      end Host_Unit;

      Host : constant Node_Id    := Host_Unit;
      Aux  : constant Node_Id    := Aux_Decls_Node (Host);
      Loc  : constant Source_Ptr := Sloc (Unit (Host));
      --  The declarations are in the main unit, which generates their code

      procedure Mark_Link_Once (First_D : Node_Id);
      --  Set Is_Link_Once on the public entities declared by the
      --  declaration First_D and the declarations that follow it in its
      --  list, including the freeze actions

      function Wrapper_Name return Name_Id;
      --  Return the name of the wrapper: the expanded name of Typ, with
      --  double underscores, followed by NIU (standard__stringNIU)

      --------------------
      -- Mark_Link_Once --
      --------------------

      procedure Mark_Link_Once (First_D : Node_Id) is
         D : Node_Id;
         E : Entity_Id;

      begin
         D := First_D;
         while Present (D) loop
            E := Empty;

            case Nkind (D) is
               when N_Freeze_Entity =>
                  if Present (Actions (D)) then
                     Mark_Link_Once (First (Actions (D)));
                  end if;

               when N_Full_Type_Declaration
                  | N_Subprogram_Declaration
               =>
                  E := Defining_Entity (D);

               when N_Subprogram_Body =>
                  E := Unique_Defining_Entity (D);

               when others =>
                  null;
            end case;

            if Present (E) and then Is_Public (E) then
               Set_Is_Link_Once (E);
            end if;

            Next (D);
         end loop;
      end Mark_Link_Once;

      ------------------
      -- Wrapper_Name --
      ------------------

      function Wrapper_Name return Name_Id is
         Buf : Bounded_String;

         procedure Append_Scope (S : Entity_Id);
         --  Append the expanded name of scope S followed by "__"

         ------------------
         -- Append_Scope --
         ------------------

         procedure Append_Scope (S : Entity_Id) is
         begin
            if Present (S) and then S /= Standard_Standard then
               Append_Scope (Scope (S));
               Append (Buf, Chars (S));
            else
               Append (Buf, "standard");
            end if;

            Append (Buf, "__");
         end Append_Scope;

      begin
         Append_Scope (Scope (Typ));
         Append (Buf, Chars (Typ));
         Append (Buf, "NIU");
         return Name_Find (Buf);
      end Wrapper_Name;

      --  Local variables

      Saved_Ghost_Config : constant Ghost_Config_Type := Ghost_Config;
      S_Expander_Active  : constant Boolean           := Expander_Active;
      S_Full_Analysis    : constant Boolean           := Full_Analysis;
      S_In_Spec_Expr     : constant Boolean           := In_Spec_Expression;
      S_Inside_A_Generic : constant Boolean           := Inside_A_Generic;

      Generic_Main : constant Boolean :=
        Nkind (Unit (Host)) in N_Generic_Package_Declaration
                             | N_Generic_Subprogram_Declaration;
      --  A generic unit is compiled, which gets no code

      Anchor  : Node_Id;
      Context : Elist_Id;
      Last_D  : Node_Id;
      W       : Entity_Id;

   --  Start of processing for Build_Foreign_Wrapper

   begin
      --  The wrapper is shared by all the null inclusions of Typ, so it gets
      --  the Ghost mode of Typ, not that of the null inclusion

      Set_Ghost_Mode (Typ);

      Anchor := Make_Null_Statement (Loc);

      if No (Declarations (Aux)) then
         Set_Declarations (Aux, New_List);
      end if;

      Last_D := Last (Declarations (Aux));
      Append_To (Declarations (Aux), Anchor);

      --  The declarations are analyzed outside of the context of the null
      --  inclusion (as for structural instances, see Sem_Ch12.Analyze_
      --  Structural_Associations), and always expanded when code is
      --  generated: the other compilations rely on them.

      Expander_Active    :=
        Operating_Mode = Generate_Code and then not Generic_Main;
      Full_Analysis      := True;
      In_Spec_Expression := False;
      Inside_A_Generic   := False;

      --  Hide the entities and the use clauses that are visible at the null
      --  inclusion: they must not be used by a run-time unit that is loaded
      --  on demand during the analysis of these declarations. Semantics does
      --  it for such a unit, except when the current scope is Standard.

      Context := Save_Scope_Stack;
      Push_Scope (Standard_Standard);

      W :=
        Build_Wrapper
          (Typ    => Typ,
           Desig  => Typ,
           Decl   => Anchor,
           Loc    => Loc,
           Shared => True,
           Nam    => Wrapper_Name);

      --  The wrapper is frozen here (there is no end of declarative part
      --  after it), so that its type support subprograms (init proc,
      --  Finalize_Address) are also declared in the main unit.

      if Expander_Active then
         declare
            L : constant List_Id := Freeze_Entity (W, Anchor);
         begin
            if Present (L) then
               Insert_List_Before_And_Analyze (Anchor, L);
            end if;
         end;

         --  An inline wrapper has no subprograms

         if not Is_Inline_Optional (W) then
            Insert_List_Before_And_Analyze (Anchor, Make_Wrapper_Bodies (W));
         end if;
      end if;

      Pop_Scope;
      Restore_Scope_Stack (Context);
      Restore_Ghost_Region (Saved_Ghost_Config);

      Expander_Active    := S_Expander_Active;
      Full_Analysis      := S_Full_Analysis;
      In_Spec_Expression := S_In_Spec_Expr;
      Inside_A_Generic   := S_Inside_A_Generic;

      Remove (Anchor);

      if Present (Last_D) then
         Mark_Link_Once (Next (Last_D));
      else
         Mark_Link_Once (First (Declarations (Aux)));
      end if;

      --  A generic unit gets no code, and the back end does not elaborate
      --  what the declarations of its wrappers refer to: once analyzed,
      --  they are removed from its tree (the entities remain).

      if Generic_Main then
         loop
            declare
               D : constant Node_Id :=
                 (if Present (Last_D) then Next (Last_D)
                  else First (Declarations (Aux)));
            begin
               exit when No (D);
               Remove (D);
            end;
         end loop;
      end if;

      return W;
   end Build_Foreign_Wrapper;

   --------------------------
   -- Build_Inline_Wrapper --
   --------------------------

   function Build_Inline_Wrapper
     (Typ  : Entity_Id;
      Nam  : Name_Id;
      Decl : Node_Id;
      Loc  : Source_Ptr) return Entity_Id
   is
      W_Id   : constant Entity_Id := Make_Defining_Identifier (Loc, Nam);
      W_Decl : constant Node_Id :=
        Make_Full_Type_Declaration (Loc,
          Defining_Identifier => W_Id,
          Type_Definition     => Make_Inline_Definition (Typ, Loc));

   begin
      Insert_Before (Decl, W_Decl);
      Analyze (W_Decl);

      Set_Is_Internal        (W_Id);
      Set_Is_Inline_Optional (W_Id);

      return W_Id;
   end Build_Inline_Wrapper;

   ----------------------------------
   -- Build_Pending_Wrapper_Bodies --
   ----------------------------------

   procedure Build_Pending_Wrapper_Bodies (Typ : Entity_Id) is
      procedure Append_Invariant_Bodies;
      --  Move the bodies of the invariant procedures of Typ to the end of its
      --  freeze actions. They have been appended at the end of the package
      --  specification, but may pass the object for a parameter null or Typ:
      --  the wrapper must be frozen, and have its Finalize_Address procedure,
      --  when they are analyzed.

      procedure Append_Pending_Freeze_Node (E : Entity_Id);
      --  If the freeze node of E is in the same list as the freeze node of
      --  Typ, which is being expanded, and has not been expanded yet, move it
      --  to the end of the freeze actions of Typ.

      function Is_Last_View return Boolean;
      --  Return False if Typ is a private type whose full view is frozen by
      --  another freeze node: the bodies are built there. Otherwise no view
      --  of the type is frozen after Typ. The full view of a type derived
      --  from a private type may share the freeze node of Typ, be only an
      --  underlying full view, or not exist at all (if the full view of the
      --  parent is tagged, see Sem_Ch3.Build_Derived_Private_Type).

      -----------------------------
      -- Append_Invariant_Bodies --
      -----------------------------

      procedure Append_Invariant_Bodies is
         Acts   : constant List_Id := Actions (Freeze_Node (Typ));
         Act    : Node_Id := First (Acts);
         Bodies : constant List_Id := New_List;
         Next_N : Node_Id;
         Spec   : Entity_Id;

      begin
         while Present (Act) loop
            Next_N := Next (Act);

            if Nkind (Act) = N_Subprogram_Body then
               Spec := Corresponding_Spec (Act);

               if Present (Spec)
                 and then Ekind (Spec) = E_Procedure
                 and then (Is_Invariant_Procedure (Spec)
                            or else Is_Partial_Invariant_Procedure (Spec))
               then
                  Remove (Act);
                  Append (Act, Bodies);
               end if;
            end if;

            Act := Next_N;
         end loop;

         Append_List (Bodies, Acts);
      end Append_Invariant_Bodies;

      --------------------------------
      -- Append_Pending_Freeze_Node --
      --------------------------------

      procedure Append_Pending_Freeze_Node (E : Entity_Id) is
         F : constant Node_Id := Freeze_Node (E);

      begin
         if Present (F)
           and then not Analyzed (F)
           and then In_Same_List (F, Freeze_Node (Typ))
         then
            Remove (F);
            Append_Freeze_Action (Typ, F);
         end if;
      end Append_Pending_Freeze_Node;

      ------------------
      -- Is_Last_View --
      ------------------

      function Is_Last_View return Boolean is
         Full : Entity_Id;

      begin
         if not Is_Private_Type (Typ) then
            return True;
         end if;

         Full := Full_View (Typ);

         if No (Full) then
            Full := Underlying_Full_View (Typ);
         end if;

         return No (Full) or else Freeze_Node (Full) = Freeze_Node (Typ);
      end Is_Last_View;

      --  Local variables

      W : Entity_Id := Optional_Wrapper (Typ);

   --  Start of processing for Build_Pending_Wrapper_Bodies

   begin
      --  The wrapper may still be attached to the incomplete view of Typ,
      --  or, for an array type, to its first subtype when Typ is the base
      --  type. (The first subtype of an elementary type is frozen after its
      --  base type, and the bodies are built then.)

      if No (W) and then Present (Incomplete_View (Typ)) then
         W := Optional_Wrapper (Incomplete_View (Typ));
      end if;

      if No (W)
        and then Is_Composite_Type (Typ)
        and then First_Subtype (Typ) /= Typ
      then
         W := Optional_Wrapper (First_Subtype (Typ));
      end if;

      --  A wrapper declared in an ignored Ghost scope is removed with that
      --  scope, together with all its uses, so it gets no bodies.

      if Present (W)
        and then not Is_Inline_Optional (W)
        and then (Base_Type (Optional_Designated_Type (W)) = Base_Type (Typ)
                   or else Base_Type (Underlying_Type
                             (Optional_Designated_Type (W))) = Base_Type (Typ))
        and then not Bodies_Built (W)
        and then Is_Last_View
        and then not In_Ignored_Ghost_Scope (W)
      then
         --  In general the wrapper is frozen by the first of its bodies. But
         --  if Typ and the wrapper are frozen together, as the components of
         --  a type (record C : T; D : null or T; end record), the wrapper is
         --  already frozen and its freeze node follows that of Typ, although
         --  the bodies need the Finalize_Address procedure generated there.

         Append_Pending_Freeze_Node (Optional_Access_Type (W));
         Append_Pending_Freeze_Node (W);

         Append_Freeze_Actions (Typ, Make_Wrapper_Bodies (W));
         Append_Invariant_Bodies;
      end if;

      --  Typ is an optional wrapper whose bodies are not built yet (they
      --  are built when the designated type is frozen, which may be much
      --  later): its subprograms are frozen with it, so that they can be
      --  called from code placed between the two (for example the body of
      --  an instance inlined with -gnatN, whose predefined equality calls
      --  the equality of the wrapper).

      if Is_Optional_Wrapper (Typ)
        and then not Bodies_Built (Typ)
        and then not In_Ignored_Ghost_Scope (Typ)
      then
         declare
            type Subps is array (1 .. 5) of Entity_Id;

            Ptr : constant Entity_Id := Optional_Access_Type (Typ);
            L   : List_Id;
         begin
            for S of Subps'(Optional_Wrapper_Adjust (Typ),
                            Optional_Wrapper_Finalize (Typ),
                            Optional_Wrapper_Equality (Typ),
                            Optional_Wrapper_Move (Typ),
                            (if Present (Ptr)
                             then Optional_Wrapper_Release (Ptr)
                             else Empty))
            loop
               if Present (S)
                 and then Has_Delayed_Freeze (S)
                 and then not Is_Frozen (S)
               then
                  L := Freeze_Entity (S, Parent (Typ));

                  if Present (L) and then not Is_Empty_List (L) then
                     Append_Freeze_Actions (Typ, L);
                  end if;
               end if;
            end loop;
         end;
      end if;
   end Build_Pending_Wrapper_Bodies;

   -------------------
   -- Build_Wrapper --
   -------------------

   function Build_Wrapper
     (Typ    : Entity_Id;
      Desig  : Entity_Id;
      Decl   : Node_Id;
      Loc    : Source_Ptr;
      Shared : Boolean;
      Nam    : Name_Id := No_Name) return Entity_Id
   is
      function Make_Spec (Proc_Id : Entity_Id; W : Entity_Id) return Node_Id;
      --  Build the declaration of procedure Proc_Id (V : in out W)

      ---------------
      -- Make_Spec --
      ---------------

      function Make_Spec (Proc_Id : Entity_Id; W : Entity_Id) return Node_Id
      is
      begin
         return
           Make_Subprogram_Declaration (Loc,
             Specification =>
               Make_Procedure_Specification (Loc,
                 Defining_Unit_Name       => Proc_Id,
                 Parameter_Specifications => New_List (
                   Make_Parameter_Specification (Loc,
                     Defining_Identifier =>
                       Make_Defining_Identifier (Loc, Name_V),
                     In_Present          => True,
                     Out_Present         => True,
                     Parameter_Type      => New_Occurrence_Of (W, Loc)))));
      end Make_Spec;

      --  Local variables

      Saved_Ghost_Config : constant Ghost_Config_Type := Ghost_Config;
      --  Save the Ghost-related attributes to restore on exit

      Index : Nat := 0;
      W_Nam : Name_Id;

      Adj_Decl : Node_Id;
      Adj_Id   : Entity_Id;
      Eq_Decl  : Node_Id;
      Eq_Id    : Entity_Id;
      Fin_Decl : Node_Id;
      Fin_Id   : Entity_Id;
      Mov_Decl : Node_Id;
      Mov_Id   : Entity_Id;
      Ptr_Decl : Node_Id;
      Ptr_Id   : Entity_Id;
      Rel_Decl  : Node_Id;
      Rel_Id    : Entity_Id;
      W_Decl   : Node_Id;
      W_Id     : Entity_Id;

   --  Start of processing for Build_Wrapper

   begin
      --  A shared wrapper is used by all the null inclusions of Typ, so it
      --  must not inherit the Ghost mode of the declaration being analyzed
      --  (an ignored Ghost object would make it ignored Ghost code, removed
      --  at the end of the compilation): give it the Ghost mode of Typ.

      if Shared then
         Set_Ghost_Mode (Typ);
      end if;

      --  The names are derived from the name of the type, so that they are
      --  the same in all the compilations that analyze a given package spec.
      --  A serial number is added if the name is already used in the scope
      --  (wrappers of homonym types declared in different scopes).

      if Nam /= No_Name then
         W_Nam := Nam;
      else
         loop
            W_Nam := New_External_Name (Chars (Typ), "NI", Index);
            exit when No (Current_Entity_In_Scope (W_Nam));
            Index := Index + 1;
         end loop;
      end if;

      if Is_Inline_Candidate (Typ) then
         W_Id := Build_Inline_Wrapper (Typ, W_Nam, Decl, Loc);

         if Shared then
            Set_Optional_Wrapper (Typ, W_Id);
         end if;

         Restore_Ghost_Region (Saved_Ghost_Config);
         return W_Id;
      end if;

      Ptr_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'R'));
      W_Id   := Make_Defining_Identifier (Loc, W_Nam);
      Adj_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'A'));
      Fin_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'F'));
      Eq_Id  := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'E'));
      Rel_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'D'));
      Mov_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'M'));

      --  Generate:
      --    type TNIR is access T;

      Ptr_Decl :=
        Make_Full_Type_Declaration (Loc,
          Defining_Identifier => Ptr_Id,
          Type_Definition     =>
            Make_Access_To_Object_Definition (Loc,
              Subtype_Indication => New_Occurrence_Of (Desig, Loc)));

      Insert_Before (Decl, Ptr_Decl);
      Analyze (Ptr_Decl);

      Set_Is_Internal               (Ptr_Id);
      Set_Is_Optional_Wrapper_Access (Ptr_Id);

      --  Generate:
      --    type TNI is record
      --       _p : TNIR;
      --    end record;

      W_Decl :=
        Make_Full_Type_Declaration (Loc,
          Defining_Identifier => W_Id,
          Type_Definition     =>
            Make_Record_Definition (Loc,
              Component_List =>
                Make_Component_List (Loc,
                  Component_Items => New_List (
                    Make_Component_Declaration (Loc,
                      Defining_Identifier  =>
                        Make_Defining_Identifier (Loc,
                          Wrapper_Component_Name),
                      Component_Definition =>
                        Make_Component_Definition (Loc,
                          Aliased_Present    => False,
                          Subtype_Indication =>
                            New_Occurrence_Of (Ptr_Id, Loc)))))));

      Insert_Before (Decl, W_Decl);
      Analyze (W_Decl);

      --  The wrapper is a controlled type with strict finalization (relaxed
      --  finalization would propagate to the enclosing types, whose access
      --  types would then get no finalization collection). These flags must
      --  be set before the wrapper or an enclosing type is frozen.

      Set_Is_Internal          (W_Id);
      Set_Is_Optional_Wrapper  (W_Id);
      Set_Is_Controlled_Active (W_Id);

      --  Generate:
      --    procedure TNIA (V : in out TNI);
      --    procedure TNIF (V : in out TNI);

      Adj_Decl := Make_Spec (Adj_Id, W_Id);
      Insert_Before (Decl, Adj_Decl);
      Analyze (Adj_Decl);

      Fin_Decl := Make_Spec (Fin_Id, W_Id);
      Insert_Before (Decl, Fin_Decl);
      Analyze (Fin_Decl);

      --  Generate:
      --    function TNIE (L, R : TNI) return Boolean;

      Eq_Decl :=
        Make_Subprogram_Declaration (Loc,
          Specification =>
            Make_Function_Specification (Loc,
              Defining_Unit_Name       => Eq_Id,
              Parameter_Specifications => New_List (
                Make_Parameter_Specification (Loc,
                  Defining_Identifier =>
                    Make_Defining_Identifier (Loc, Name_L),
                  Parameter_Type      => New_Occurrence_Of (W_Id, Loc)),
                Make_Parameter_Specification (Loc,
                  Defining_Identifier =>
                    Make_Defining_Identifier (Loc, Name_R),
                  Parameter_Type      => New_Occurrence_Of (W_Id, Loc))),
              Result_Definition        =>
                New_Occurrence_Of (Standard_Boolean, Loc)));
      Insert_Before (Decl, Eq_Decl);
      Analyze (Eq_Decl);

      --  Generate:
      --    procedure TNID (V : TNIR);

      --  The release procedure of a detached block, called by its last
      --  unpin. Like the release check of Finalize and the pins of Adjust
      --  and of the equality (see Make_Wrapper_Bodies), it is generated
      --  whatever the state of the interference check: the check may be
      --  suppressed where the type is declared and not where its values are
      --  used (pinned), or the reverse, and units compiled with different
      --  switches must link and protect each other's implicit releases.
      --  Suppressing the check only removes the pins and the explicit
      --  release checks from the code compiled with the check suppressed.

      Rel_Decl :=
        Make_Subprogram_Declaration (Loc,
          Specification =>
            Make_Procedure_Specification (Loc,
              Defining_Unit_Name       => Rel_Id,
              Parameter_Specifications => New_List (
                Make_Parameter_Specification (Loc,
                  Defining_Identifier =>
                    Make_Defining_Identifier (Loc, Name_V),
                  Parameter_Type      =>
                    New_Occurrence_Of (Ptr_Id, Loc)))));
      Insert_Before (Decl, Rel_Decl);
      Analyze (Rel_Decl);

      Set_Optional_Wrapper_Release (W_Id, Rel_Id);
      Set_Optional_Wrapper_Release (Ptr_Id, Rel_Id);

      --  Generate:
      --    function TNIM (V : in out TNI; C : Boolean) return TNI;

      --  The function of attribute Move (see Expand_Move_Attribute)

      Mov_Decl :=
        Make_Subprogram_Declaration (Loc,
          Specification =>
            Make_Function_Specification (Loc,
              Defining_Unit_Name       => Mov_Id,
              Parameter_Specifications => New_List (
                Make_Parameter_Specification (Loc,
                  Defining_Identifier =>
                    Make_Defining_Identifier (Loc, Name_V),
                  In_Present          => True,
                  Out_Present         => True,
                  Parameter_Type      => New_Occurrence_Of (W_Id, Loc)),
                Make_Parameter_Specification (Loc,
                  Defining_Identifier =>
                    Make_Defining_Identifier (Loc, Name_C),
                  Parameter_Type      =>
                    New_Occurrence_Of (Standard_Boolean, Loc))),
              Result_Definition        => New_Occurrence_Of (W_Id, Loc)));
      Insert_Before (Decl, Mov_Decl);
      Analyze (Mov_Decl);

      Set_Optional_Wrapper_Move (W_Id, Mov_Id);

      Set_Optional_Wrapper_Adjust   (W_Id, Adj_Id);
      Set_Optional_Wrapper_Equality (W_Id, Eq_Id);
      Set_Optional_Wrapper_Finalize (W_Id, Fin_Id);

      --  The wrapper of a private type is also recorded on its full view: the
      --  two entities exchange their contents where the full view is visible
      --  (see Sem_Ch7.Exchange_Declarations).

      if Shared then
         Set_Optional_Wrapper (Typ, W_Id);

         if Is_Private_Type (Typ) and then Present (Full_View (Typ)) then
            Set_Optional_Wrapper (Full_View (Typ), W_Id);
         end if;
      end if;

      Restore_Ghost_Region (Saved_Ghost_Config);
      return W_Id;
   end Build_Wrapper;

   ----------------------------
   -- Call_May_Run_User_Code --
   ----------------------------

   function Call_May_Run_User_Code (N : Node_Id) return Boolean is
      Nam  : constant Node_Id := Name (N);
      Subp : Entity_Id;
      Typ  : Entity_Id;

      function Finalizer_May_Run_User_Code (A : Node_Id) return Boolean;
      --  A is the actual for the Finalize_Address formal of Finalize_Object:
      --  the access to the finalization procedure of the type of the object.
      --  True unless that procedure is a compiler-generated subprogram whose
      --  body calls no subprogram that may execute user code.

      ---------------------------------
      -- Finalizer_May_Run_User_Code --
      ---------------------------------

      function Finalizer_May_Run_User_Code (A : Node_Id) return Boolean is
         Bod : Node_Id;
         FD  : Entity_Id;

      begin
         if Nkind (A) /= N_Attribute_Reference
           or else not Is_Entity_Name (Prefix (A))
         then
            return True;
         end if;

         FD := Entity (Prefix (A));

         if not Is_TSS (FD, TSS_Finalize_Address) then
            return True;
         end if;

         Bod := Unit_Declaration_Node (FD);

         if Nkind (Bod) = N_Subprogram_Declaration then
            if No (Corresponding_Body (Bod)) then
               return True;
            end if;

            Bod := Unit_Declaration_Node (Corresponding_Body (Bod));
         end if;

         return Nkind (Bod) /= N_Subprogram_Body
           or else Has_User_Code_Call (Bod);
      end Finalizer_May_Run_User_Code;

   --  Start of processing for Call_May_Run_User_Code

   begin
      --  Dispatching calls, entry calls and calls through access values,
      --  except those of the run-time library (System.Soft_Links)

      if Nkind (N) in N_Subprogram_Call
        and then Present (Controlling_Argument (N))
      then
         return True;

      elsif Nkind (Nam) = N_Explicit_Dereference
        and then Is_Entity_Name (Prefix (Nam))
        and then Present (Entity (Prefix (Nam)))
      then
         return not Is_Safe_Run_Time_Entity (Entity (Prefix (Nam)));

      elsif not Is_Entity_Name (Nam) or else No (Entity (Nam)) then
         return True;
      end if;

      Subp := Entity (Nam);

      --  The finalization of an object attached to a master node (an object
      --  local to a block of the region, such as a temporary of the
      --  assignment of an optional object) calls the finalization procedure
      --  of its type.

      if Is_RTE (Subp, RE_Finalize_Object) then
         return
           Finalizer_May_Run_User_Code
             (Next_Actual (First_Actual (N)));

      --  The run-time library calls no user code, except the units that
      --  have callbacks (see Is_Safe_Run_Time_Entity). This includes the
      --  objects of access-to-subprogram types of System.Soft_Links.

      elsif Is_Safe_Run_Time_Entity (Subp) then
         return False;

      --  The discriminant-checking functions built by the compiler only
      --  compare discriminant values (see Exp_Ch3.Build_Discr_Checking_
      --  Funcs), as do the discriminant-dependent size functions.

      elsif Ekind (Subp) = E_Function
        and then (Is_Discriminant_Check_Function (Subp)
                   or else Is_Discrim_SO_Function (Subp))
      then
         return False;

      elsif not Is_Subprogram (Subp) or else No (First_Formal (Subp)) then
         return True;
      end if;

      Typ := Base_Type (Etype (First_Formal (Subp)));

      --  The subprograms of the optional wrappers, and the type support
      --  subprograms built by the compiler, reach user code only through
      --  the designated or component types.

      if Is_Optional_Wrapper (Typ) then
         if Subp = Optional_Wrapper_Adjust (Typ) then
            return Type_May_Run_User_Code (Typ, Copy_Op);
         elsif Subp = Optional_Wrapper_Finalize (Typ) then
            return Type_May_Run_User_Code (Typ, Finalize_Op);
         elsif Subp = Optional_Wrapper_Equality (Typ) then
            return Type_May_Run_User_Code (Typ, Equality_Op);

         --  (the Move function only moves the pointer, see Expand_Move_
         --  Attribute)

         elsif Subp = Optional_Wrapper_Move (Typ) then
            return False;

         --  (the initialization procedure of a wrapper only sets its
         --  pointer to null: the wrapper has no Initialize procedure,
         --  review 11, fuzz seed 6100114)

         elsif Is_Init_Proc (Subp) then
            return False;
         end if;

      elsif Is_Optional_Wrapper_Access (Typ)
        and then Subp = Optional_Wrapper_Release (Typ)
      then
         return Type_May_Run_User_Code (Designated_Type (Typ), Finalize_Op);

      elsif Is_TSS (Subp, TSS_Deep_Adjust) then
         return Type_May_Run_User_Code (Typ, Copy_Op);

      elsif Is_TSS (Subp, TSS_Deep_Finalize) then
         return Type_May_Run_User_Code (Typ, Finalize_Op);

      --  An initialization procedure built by the compiler whose body calls
      --  no subprogram that may execute user code (the default
      --  initialization of an aggregate with box components of optional
      --  types, for example, review 11, fuzz seed 6100114)

      elsif Is_Init_Proc (Subp) then
         declare
            Bod : Node_Id := Unit_Declaration_Node (Subp);
         begin
            if Nkind (Bod) = N_Subprogram_Declaration then
               if No (Corresponding_Body (Bod)) then
                  return True;
               end if;

               Bod := Unit_Declaration_Node (Corresponding_Body (Bod));
            end if;

            return Nkind (Bod) /= N_Subprogram_Body
              or else Has_User_Code_Call (Bod);
         end;
      end if;

      return True;
   end Call_May_Run_User_Code;

   -----------------------
   -- Called_Subprogram --
   -----------------------

   function Called_Subprogram (Subp : Entity_Id) return Entity_Id is
   begin
      if Null_Inclusions_Used
        and then Is_Subprogram (Subp)
        and then Present (Alias (Subp))
        and then Ultimate_Alias (Subp) /= Subp
      then
         return Ultimate_Alias (Subp);
      else
         return Empty;
      end if;
   end Called_Subprogram;

   -------------------------------
   -- Capture_Assignment_Source --
   -------------------------------

   function Capture_Assignment_Source (N : Node_Id) return Boolean is
      Loc : constant Source_Ptr := Sloc (N);
      Lhs : constant Node_Id    := Name (N);
      Rhs : constant Node_Id    := Expression (N);

      procedure Distribute_Conditional;
      --  Rewrite N, whose source is a conditional expression, as an if or
      --  case statement with an assignment of each dependent expression.

      function Needs_Context (Expr : Node_Id) return Boolean;
      --  True if Expr is an array aggregate with an others choice (possibly
      --  as a dependent expression of a conditional expression), whose
      --  bounds are given by the constraint of the target.

      ----------------------------
      -- Distribute_Conditional --
      ----------------------------

      procedure Distribute_Conditional is
         Is_First : Boolean := True;

         function Assign (Expr : Node_Id) return List_Id;
         --  Return the assignment of Expr to the target (or to a copy of the
         --  target after the first one), which is considered as coming from
         --  the source, so that it is processed as the original one (see
         --  Is_Distributed_Assignment).

         ------------
         -- Assign --
         ------------

         function Assign (Expr : Node_Id) return List_Id is
            Target : Node_Id;
            Stmt   : Node_Id;

         begin
            if Is_First then
               Target   := Lhs;
               Is_First := False;
            else
               Target := New_Copy_Tree (Lhs);
            end if;

            Stmt :=
              Make_Assignment_Statement (Sloc (Expr),
                Name       => Target,
                Expression => Expr);
            Set_Comes_From_Source (Stmt, True);

            return New_List (Stmt);
         end Assign;

         --  Local variables

         Alt       : Node_Id;
         Alts      : List_Id;
         Cond      : Node_Id;
         Else_Expr : Node_Id;
         Stmt      : Node_Id;
         Then_Expr : Node_Id;

      --  Start of processing for Distribute_Conditional

      begin
         --  Generate:
         --    if Cond then Lhs := Then_Expr; else Lhs := Else_Expr; end if;

         if Nkind (Rhs) = N_If_Expression then
            Cond      := Remove_Head (Expressions (Rhs));
            Then_Expr := Remove_Head (Expressions (Rhs));
            Else_Expr := Remove_Head (Expressions (Rhs));

            Stmt :=
              Make_If_Statement (Loc,
                Condition       => Cond,
                Then_Statements => Assign (Then_Expr),
                Else_Statements => Assign (Else_Expr));

         --  Generate:
         --    case Expr is
         --       when Choices => Lhs := Expression;
         --       ...
         --    end case;

         else
            Alts := New_List;
            Alt  := First (Alternatives (Rhs));
            while Present (Alt) loop
               Append_To (Alts,
                 Make_Case_Statement_Alternative (Sloc (Alt),
                   Discrete_Choices => Discrete_Choices (Alt),
                   Statements       => Assign (Expression (Alt))));
               Next (Alt);
            end loop;

            Stmt :=
              Make_Case_Statement (Loc,
                Expression   => Expression (Rhs),
                Alternatives => Alts);
         end if;

         Rewrite (N, Stmt);
         Analyze (N);
      end Distribute_Conditional;

      -------------------
      -- Needs_Context --
      -------------------

      function Needs_Context (Expr : Node_Id) return Boolean is
         Alt   : Node_Id;
         Assoc : Node_Id;

      begin
         case Nkind (Expr) is
            when N_Aggregate =>
               if Present (Component_Associations (Expr)) then
                  Assoc := Last (Component_Associations (Expr));

                  return Nkind (Assoc) = N_Component_Association
                    and then Nkind (First (Choices (Assoc))) = N_Others_Choice;
               end if;

               return False;

            when N_If_Expression =>
               Alt := Next (First (Expressions (Expr)));
               while Present (Alt) loop
                  if Needs_Context (Alt) then
                     return True;
                  end if;

                  Next (Alt);
               end loop;

               return False;

            when N_Case_Expression =>
               Alt := First (Alternatives (Expr));
               while Present (Alt) loop
                  if Needs_Context (Expression (Alt)) then
                     return True;
                  end if;

                  Next (Alt);
               end loop;

               return False;

            when others =>
               return False;
         end case;
      end Needs_Context;

      --  Local variables

      Blk          : Node_Id;
      Close_Region : Boolean;
      Decls        : List_Id;
      Indic        : Node_Id;
      Lhs_Copy     : Node_Id;
      Rhs_Copy     : Node_Id;
      Subt         : Entity_Id;
      Tmp          : Entity_Id;
      Typ          : Entity_Id;

   --  Start of processing for Capture_Assignment_Source

   begin
      --  Assignments generated by the compiler, and assignments with target
      --  names (which are analyzed without expansion) are not processed, nor
      --  is any assignment in a compilation that uses no null inclusion.

      if not Null_Inclusions_Used
        or else not Expander_Active
        or else not Comes_From_Source (N)
        or else Has_Target_Names (N)
        or else Analyzed (Lhs)
        or else Analyzed (Rhs)
      then
         return False;
      end if;

      --  The decision is made on copies of the target and of the source,
      --  analyzed without expansion, so that no check or other action is
      --  inserted for them: the actions of the target must be evaluated
      --  after the source when the source is captured.

      Lhs_Copy := New_Copy_Tree (Lhs);
      Set_Parent (Lhs_Copy, N);
      Preanalyze_Without_Errors (Lhs_Copy);

      if Nkind (Lhs_Copy) not in N_Subexpr or else Is_Overloaded (Lhs_Copy)
      then
         return False;
      end if;

      Typ := Etype (Lhs_Copy);

      if No (Typ)
        or else Typ = Any_Type
        or else not Is_Type (Typ)
        or else Is_Limited_Type (Typ)
        or else Is_Class_Wide_Type (Typ)
      then
         return False;

      --  A conditional expression assigned to an optional object, or to an
      --  object with optional parts, is distributed over its dependent
      --  expressions, so that each of them is assigned with the protocol
      --  that suits it (move of a new value, copy of an object, capture of
      --  a source that may lie in storage owned by the target).

      elsif Nkind (Rhs) in N_Case_Expression | N_If_Expression
        and then (Is_Optional_Wrapper (Typ)
                   or else Has_Optional_Component (Typ))
      then
         Distribute_Conditional;
         return True;

      --  Interference check: if the target owns storage (it is optional or
      --  has optional parts), the source goes through the dereference of an
      --  optional object, and the assignment may execute user code (calls in
      --  the source, user-defined Adjust or Finalize), the region of the
      --  source (see Process_Pin_Region) must be closed before the target is
      --  replaced or finalized, otherwise its own pins would make the
      --  assignment fail (X := X.Left, N := N.Next with user-defined Adjust).

      elsif not Has_Optional_Dereference (Lhs_Copy)
        and then not (Pins_Enabled
                       and then (Is_Optional_Wrapper (Typ)
                                  or else Has_Optional_Component (Typ)))
      then
         return False;
      end if;

      Rhs_Copy := New_Copy_Tree (Rhs);
      Set_Parent (Rhs_Copy, N);

      --  An aggregate is resolved with the type of the target (the
      --  designated type for an optional object), so that its components
      --  are analyzed, and their calls and dereferences are seen

      if Nkind (Rhs) in N_Aggregate
                      | N_Delta_Aggregate
                      | N_Extension_Aggregate
      then
         declare
            Status : constant Boolean := Get_Ignore_Errors;
         begin
            Set_Ignore_Errors (True);

            --  (the source of an assignment with target names has already been
            --  converted to the type of an optional target)

            if Is_Optional_Wrapper (Typ)
              and then not Is_Optional_Aggregate (Rhs)
            then
               Preanalyze_And_Resolve
                 (Rhs_Copy, Optional_Designated_Type (Typ));
            else
               Preanalyze_And_Resolve (Rhs_Copy, Typ);
            end if;

            Set_Ignore_Errors (Status);
         end;

      --  Likewise a qualified aggregate (FP2), resolved with its subtype
      --  mark: its components are analyzed only when it is resolved

      elsif Nkind (Rhs) = N_Qualified_Expression
        and then Nkind (Expression (Rhs)) in N_Aggregate
                                           | N_Delta_Aggregate
                                           | N_Extension_Aggregate
      then
         declare
            Status : constant Boolean := Get_Ignore_Errors;
         begin
            Set_Ignore_Errors (True);
            Preanalyze_And_Resolve (Rhs_Copy);
            Set_Ignore_Errors (Status);
         end;

      else
         Preanalyze_Without_Errors (Rhs_Copy);
      end if;

      Close_Region :=
        Pins_Enabled
          and then (Is_Optional_Wrapper (Typ)
                     or else Has_Optional_Component (Typ))
          and then Has_Pinnable_Part (Rhs_Copy, Typ, Lhs_Copy)
          and then (not Has_No_Side_Effects (Rhs_Copy)
                     or else Type_May_Run_User_Code (Typ, Copy_Op)
                     or else Type_May_Run_User_Code (Typ, Finalize_Op)

                     --  The predicate of the target is checked on the source

                     or else (Is_Optional_Wrapper (Typ)
                               and then Predicate_Enabled (Typ)));

      --  Not for an assignment of an object to itself, which does nothing
      --  (and pins no block that it releases)

      if Close_Region
        and then Has_No_Side_Effects (Rhs_Copy)
        and then Same_Object (Lhs_Copy, Rhs_Copy)
      then
         Close_Region := False;
      end if;

      if not Close_Region
        and then (Has_No_Side_Effects (Rhs_Copy)
                   or else not Has_Optional_Dereference (Lhs_Copy))
      then
         return False;
      end if;

      --  The subtype of the temporary: the subtype of the target when it is
      --  known statically, otherwise an unconstrained one (the value is then
      --  converted to the subtype of the target by the assignment, with the
      --  same checks as in the original assignment).

      if Is_Elementary_Type (Typ)
        or else Is_Optional_Wrapper (Typ)
      then
         Subt := Typ;

      elsif Is_Array_Type (Typ) then
         if Nkind (Lhs) /= N_Slice
           and then Is_Constrained (Typ)
           and then Compile_Time_Known_Bounds (Typ)
         then
            Subt := Typ;
         else
            Subt := Base_Type (Typ);
         end if;

      elsif Is_Record_Type (Typ) and then Has_Discriminants (Typ) then
         Subt := Base_Type (Typ);

      else
         Subt := Typ;
      end if;

      Decls := New_List;
      Indic := New_Occurrence_Of (Subt, Loc);

      --  An aggregate with an others choice needs the constraint of the
      --  target. For a slice, its bounds are evaluated first (into the
      --  constants Lo and Hi, which also replace them in the target):

      --       Lo  : constant Index := Low_Bound;
      --       Hi  : constant Index := High_Bound;
      --       Tmp : constant Arr (Lo .. Hi) := Rhs;
      --    begin
      --       Prefix (Lo .. Hi) := Tmp;

      --  Otherwise the constraint of the target is used if the target has
      --  no side effects (it is then evaluated twice, before and after the
      --  source): Tmp : constant Arr (Lhs'Range [(J)], ...) := Rhs;

      if not Is_Constrained (Subt) and then Needs_Context (Rhs) then
         if Nkind (Lhs) = N_Slice
           and then Nkind (Discrete_Range (Lhs)) = N_Range
           and then Is_Array_Type (Typ)
         then
            declare
               Index_Typ : constant Entity_Id :=
                 Base_Type (Etype (First_Index (Typ)));
               Hi        : constant Entity_Id := Make_Temporary (Loc, 'H');
               Lo        : constant Entity_Id := Make_Temporary (Loc, 'L');
               Rng       : constant Node_Id   := Discrete_Range (Lhs);

            begin
               Append_To (Decls,
                 Make_Object_Declaration (Loc,
                   Defining_Identifier => Lo,
                   Constant_Present    => True,
                   Object_Definition   => New_Occurrence_Of (Index_Typ, Loc),
                   Expression          => Low_Bound (Rng)));
               Append_To (Decls,
                 Make_Object_Declaration (Loc,
                   Defining_Identifier => Hi,
                   Constant_Present    => True,
                   Object_Definition   => New_Occurrence_Of (Index_Typ, Loc),
                   Expression          => High_Bound (Rng)));

               Set_Discrete_Range (Lhs,
                 Make_Range (Loc,
                   Low_Bound  => New_Occurrence_Of (Lo, Loc),
                   High_Bound => New_Occurrence_Of (Hi, Loc)));

               Indic :=
                 Make_Subtype_Indication (Loc,
                   Subtype_Mark => New_Occurrence_Of (Subt, Loc),
                   Constraint   =>
                     Make_Index_Or_Discriminant_Constraint (Loc,
                       Constraints => New_List (
                         Make_Range (Loc,
                           Low_Bound  => New_Occurrence_Of (Lo, Loc),
                           High_Bound => New_Occurrence_Of (Hi, Loc)))));
            end;

         elsif Is_Array_Type (Typ) and then Has_No_Side_Effects (Lhs_Copy)
         then
            declare
               Constraints : constant List_Id := New_List;

            begin
               for J in 1 .. Number_Dimensions (Typ) loop
                  Append_To (Constraints,
                    Make_Attribute_Reference (Loc,
                      Prefix         => New_Copy_Tree (Lhs),
                      Attribute_Name => Name_Range,
                      Expressions    => New_List (
                        Make_Integer_Literal (Loc, J))));
               end loop;

               Indic :=
                 Make_Subtype_Indication (Loc,
                   Subtype_Mark => New_Occurrence_Of (Subt, Loc),
                   Constraint   =>
                     Make_Index_Or_Discriminant_Constraint (Loc,
                       Constraints => Constraints));
            end;

         --  KNOWN GAP: a target with side effects that is not a slice and
         --  whose constraint is not static (a component whose subtype
         --  depends on a discriminant, in a prefix with side effects): the
         --  source is not captured.

         else
            return False;
         end if;
      end if;

      --  If the source is a name of a composite object (whose side effects
      --  are in its prefix, indexes or bounds) and the target has no side
      --  effects, the object is renamed rather than copied, which saves a
      --  deep copy: nothing can release or replace it between the renaming
      --  and the assignment, which copies it as the original one. Generate:
      --    declare
      --       Tmp : Subt renames Rhs;
      --    begin
      --       Lhs := Tmp;
      --    end;

      --  Not when the region of the source must be closed: the renaming of a
      --  part of the value of an optional object would not be pinned during
      --  the assignment.

      if not Is_Optional_Wrapper (Typ)
        and then not Is_Elementary_Type (Typ)
        and then not Close_Region
        and then Nkind (Rhs_Copy) in N_Explicit_Dereference
                                   | N_Indexed_Component
                                   | N_Selected_Component
                                   | N_Slice
        and then not Is_Overloaded (Rhs_Copy)
        and then Present (Etype (Rhs_Copy))
        and then Is_Object_Reference (Rhs_Copy)
        and then not Is_Dependent_Component_Of_Mutable_Object (Rhs_Copy)
        and then not Possible_Bit_Aligned_Component (Rhs_Copy)
        and then not Is_Possibly_Unaligned_Object (Rhs_Copy)
        and then Has_No_Side_Effects (Lhs_Copy)
      then
         Tmp := Make_Temporary (Loc, 'S', Rhs);

         Rewrite (N,
           Make_Block_Statement (Loc,
             Declarations               => New_List (
               Make_Object_Renaming_Declaration (Loc,
                 Defining_Identifier => Tmp,
                 Subtype_Mark        =>
                   New_Occurrence_Of (Base_Type (Typ), Loc),
                 Name                => Rhs)),
             Handled_Statement_Sequence =>
               Make_Handled_Sequence_Of_Statements (Loc,
                 Statements => New_List (
                   Make_Assignment_Statement (Loc,
                     Name       => Lhs,
                     Expression => New_Occurrence_Of (Tmp, Loc))))));

         Analyze (N);
         return True;
      end if;

      --  Otherwise generate:
      --    declare
      --       Tmp : constant Subt := Rhs;   --  a variable for a wrapper
      --    begin
      --       Lhs := Tmp;
      --    end;

      --  If the target is of an optional wrapper type, the temporary is a
      --  variable, used only by the assignment, which moves its value (see
      --  Is_Statement_Temporary).

      Tmp := Make_Temporary (Loc, 'S', Rhs);

      Append_To (Decls,
        Make_Object_Declaration (Loc,
          Defining_Identifier => Tmp,
          Constant_Present    => not Is_Optional_Wrapper (Typ),
          Object_Definition   => Indic,
          Expression          => Rhs));

      Blk :=
        Make_Block_Statement (Loc,
          Declarations               => Decls,
          Handled_Statement_Sequence =>
            Make_Handled_Sequence_Of_Statements (Loc,
              Statements => New_List (
                Make_Assignment_Statement (Loc,
                  Name       => Lhs,
                  Expression => New_Occurrence_Of (Tmp, Loc)))));

      Rewrite (N, Blk);
      Analyze (N);
      return True;
   end Capture_Assignment_Source;

   -------------------------
   -- Capture_Boxed_Value --
   -------------------------

   procedure Capture_Boxed_Value (N : Node_Id) is
      Par : Node_Id := Parent (N);
      Src : Entity_Id;
      Typ : constant Entity_Id := Base_Type (Etype (N));

   begin
      --  An assignment that takes over a new value, a function result for
      --  example, must adjust the target now: the value becomes that of a
      --  temporary (see the end of the checks in Exp_Ch5.Expand_N_Assignment_
      --  Statement).

      while Nkind (Par) in N_Qualified_Expression | N_Type_Conversion loop
         Par := Parent (Par);
      end loop;

      if Nkind (Par) = N_Assignment_Statement and then No_Ctrl_Actions (Par)
      then
         Set_No_Ctrl_Actions (Par, False);
         Set_No_Finalize_Actions (Par);
      end if;

      --  Generate:
      --    Src : constant TNI := N;

      --  This copy is finalized with the transient scope. Its value needs no
      --  pin (see Is_Fresh_Root), whereas a pin of the value of N would last
      --  until the end of the statement, too long if N is a temporary or is
      --  assigned after a call (copy back of an actual).

      Establish_Transient_Scope (N, Manage_Sec_Stack => False);
      Src := Make_Temporary (Sloc (N), 'C');
      Insert_Boxed_Temporary (N, Src, Typ, Relocate_Node (N));
      Rewrite (N, New_Occurrence_Of (Src, Sloc (N)));
      Analyze_And_Resolve (N, Typ);
   end Capture_Boxed_Value;

   ------------------------------
   -- Capture_Optional_Operand --
   ------------------------------

   procedure Capture_Optional_Operand (Opt : Node_Id) is
      Loc : constant Source_Ptr := Sloc (Opt);
      Typ : constant Entity_Id  := Etype (Opt);
      Tmp : Entity_Id;

   begin
      --  (the copy is of the base type: a copy to be checked against its own
      --  subtype would be checked, and copied, when it is declared)

      if not Is_Volatile_Optional (Opt) then
         Remove_Side_Effects (Opt);

      --  Generate:
      --    Tmp : constant TNI := Opt;

      --  Remove_Side_Effects only makes a copy of a small record, and not of
      --  a name built by the compiler.

      elsif Expander_Active then
         Tmp := Make_Temporary (Loc, 'R', Opt);
         Insert_Action (Opt,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Tmp,
             Constant_Present    => True,
             Object_Definition   => New_Occurrence_Of (Base_Type (Typ), Loc),
             Expression          => Relocate_Node (Opt)));
         Rewrite (Opt, New_Occurrence_Of (Tmp, Loc));
         Analyze_And_Resolve (Opt, Typ);
      end if;
   end Capture_Optional_Operand;

   -----------------------------
   -- Capture_Volatile_Actual --
   -----------------------------

   procedure Capture_Volatile_Actual (Opt : Node_Id) is
      Loc : constant Source_Ptr := Sloc (Opt);
      Typ : constant Entity_Id  := Etype (Opt);
      Obj : Entity_Id;
      Tmp : Entity_Id;

   begin
      --  The name of the object is evaluated once, before the call

      if Is_Entity_Name (Opt) then
         Obj := Entity (Opt);
      else
         Obj := Make_Temporary (Loc, 'T', Opt);
         Insert_Action (Opt,
           Make_Object_Renaming_Declaration (Loc,
             Defining_Identifier => Obj,
             Subtype_Mark        => New_Occurrence_Of (Typ, Loc),
             Name                => Relocate_Node (Opt)));
      end if;

      Tmp := Make_Temporary (Loc, 'R');
      Insert_Action (Opt,
        Make_Object_Declaration (Loc,
          Defining_Identifier => Tmp,
          Object_Definition   => New_Occurrence_Of (Base_Type (Typ), Loc),
          Expression          => New_Occurrence_Of (Obj, Loc)));
      Set_Is_True_Constant (Tmp, False);
      Set_Never_Set_In_Source (Tmp, False);

      --  The checks are built now because the actions made for some calls are
      --  analyzed with checks suppressed (Exp_Disp.Expand_Dispatching_Call)

      Append_New_Elmt (Tmp, Volatile_Copies);
      Append_Elmt (Obj, Volatile_Copies);
      Append_Elmt
        (Make_Expression_With_Actions (Loc,
           Actions    =>
             Make_Optional_Subtype_Checks (New_Occurrence_Of (Tmp, Loc), Typ),
           Expression => Make_Null (Loc)),
         Volatile_Copies);

      Rewrite (Opt, New_Occurrence_Of (Tmp, Loc));
      Analyze (Opt);
   end Capture_Volatile_Actual;

   -----------------------------
   -- Check_Abstract_Equality --
   -----------------------------

   procedure Check_Abstract_Equality (N : Node_Id) is
      L : constant Node_Id := Left_Opnd (N);
      R : constant Node_Id := Right_Opnd (N);

      Opt : Node_Id;

   begin
      --  A comparison with null does not use the equality of the values. In
      --  an instance, as for two values, the call raises Program_Error.

      if not Comes_From_Source (N)
        or else In_Instance
        or else Nkind (L) = N_Null
        or else Nkind (R) = N_Null
        or else (Present (Entity (N))
                  and then Ekind (Entity (N)) /= E_Operator)
      then
         return;
      end if;

      if Present (Etype (L)) and then Is_Optional_Type (Etype (L)) then
         Opt := L;
      elsif Present (Etype (R)) and then Is_Optional_Type (Etype (R)) then
         Opt := R;
      else
         return;
      end if;

      if Has_Abstract_Equality (Optional_Value_Type (Etype (Opt))) then
         declare
            Eq : constant Entity_Id :=
              Get_User_Defined_Equality
                (Base_Type (Optional_Value_Type (Etype (Opt))));
         begin
            Error_Msg_Sloc := Sloc (Eq);
            Error_Msg_NE ("cannot call abstract operation& declared#", N, Eq);
         end;
      end if;
   end Check_Abstract_Equality;

   -----------------------------
   -- Check_Call_Without_Null --
   -----------------------------

   function Check_Call_Without_Null
     (N   : Node_Id;
      Nam : Entity_Id) return Boolean
   is
      Called : constant Entity_Id := Called_Subprogram (Nam);
      Actual : Node_Id;
      F      : Entity_Id;
      OK     : Boolean := True;
      P      : Entity_Id;

      procedure Report (Nod : Node_Id);
      --  Null could be the value of Nod, an actual or the call

      ------------
      -- Report --
      ------------

      procedure Report (Nod : Node_Id) is
      begin
         Error_Msg_NE
           ("null inclusion in the profile of inherited subprogram & is not "
            & "yet supported for a formal derived type", Nod, Nam);
         OK := False;
      end Report;

   --  Start of processing for Check_Call_Without_Null

   begin
      --  The result is converted to null or T (see Resolve_Optional_
      --  Conversion).

      if Is_Optional_Type (Etype (Called))
        and then not Is_Optional_Type (Etype (Nam))
        and then Nkind (Parent (N)) = N_Qualified_Expression
        and then not Comes_From_Source (Parent (N))
      then
         Report (N);
      end if;

      F      := First_Formal (Nam);
      P      := First_Formal (Called);
      Actual := First_Actual (N);
      while Present (F) and then Present (Actual) loop

         --  Skip the formals whose actual is omitted

         if Nkind (Parent (Actual)) /= N_Parameter_Association
           or else Chars (Selector_Name (Parent (Actual))) = Chars (F)
         then
            if Is_Optional_Type (Etype (P))
              and then not Is_Optional_Type (Etype (F))
              and then Has_Optional_Interp (Actual)
            then
               Report (Actual);
            end if;

            Next_Actual (Actual);
         end if;

         Next_Formal (F);
         Next_Formal (P);
      end loop;

      return OK and then not Inside_A_Generic;
   end Check_Call_Without_Null;

   -------------------------------------
   -- Check_Inherited_Optional_Access --
   -------------------------------------

   procedure Check_Inherited_Optional_Access (N : Node_Id; Subp : Entity_Id)
   is
      Bad    : Boolean := False;
      Called : Entity_Id;
      F      : Entity_Id;
      P      : Entity_Id;

      function Narrower (D, P : Entity_Id) return Boolean is
        ((Is_Scalar_Type (D) and then Value_Range_Check_Needed (D, P))
          or else Predicate_Enabled (D));
      --  True if a value of type P must be checked against type D

      procedure Freeze_Value_Type (E : Entity_Id);
      --  Freeze the type of the values of the type of E, a formal or function,
      --  if it is an optional wrapper or designates one: its representation
      --  and its predicate must be known. The reference to the subprogram
      --  itself does not freeze its profile.

      -----------------------
      -- Freeze_Value_Type --
      -----------------------

      procedure Freeze_Value_Type (E : Entity_Id) is
         Typ : Entity_Id := Etype (E);

      begin
         if Ekind (Typ) = E_Anonymous_Access_Type then
            Typ := Designated_Type (Typ);
         end if;

         if Is_Optional_Type (Typ) then
            Freeze_Before (N, First_Subtype (Optional_Value_Type (Typ)));
         end if;
      end Freeze_Value_Type;

   --  Start of processing for Check_Inherited_Optional_Access

   begin
      if Has_Removed_Null (Subp) then
         Error_Msg_NE
           ("access to inherited subprogram & is not yet supported", N, Subp);
         Error_Msg_N ("\its profile has null inclusions", N);
         return;

      elsif not Has_Inherited_Optional (Subp) then
         return;
      end if;

      if Ekind (Subp) = E_Function then
         Freeze_Value_Type (Subp);
      end if;

      F := First_Formal (Subp);
      while Present (F) loop
         Freeze_Value_Type (F);
         Next_Formal (F);
      end loop;

      if not Check_Inherited_Optional_Call (N, Subp) then
         return;
      end if;

      Called := Inherited_Optional_Result (Subp);

      if Present (Called) then
         Bad :=
           Narrower (Optional_Value_Type (Etype (Subp)),
                     Optional_Value_Type (Etype (Called)));
      end if;

      F := First_Formal (Subp);
      while Present (F) and then not Bad loop
         P := Inherited_Optional_Formal (F);

         if Present (P)
           and then Is_Optional_Type (Etype (F))
         then
            Bad :=
              (Ekind (F) /= E_Out_Parameter
                and then Is_Inline_Optional (Etype (P))
                and then not
                  Is_Derived_From_Subtype
                    (First_Subtype (Optional_Value_Type (Etype (F))),
                     Optional_Value_Subtype (Etype (P))))
              or else
                (Ekind (F) /= E_In_Parameter
                  and then Narrower (Optional_Value_Type (Etype (F)),
                                     Optional_Value_Type (Etype (P))));
         end if;

         Next_Formal (F);
      end loop;

      if Bad then
         Error_Msg_NE
           ("access to inherited subprogram & is not yet supported", N, Subp);
         Error_Msg_N
           ("\a call must check the values of its optional parameters or "
            & "result", N);
      end if;
   end Check_Inherited_Optional_Access;

   ----------------------------------
   -- Check_Class_Wide_Conversions --
   ----------------------------------

   procedure Check_Class_Wide_Conversions
     (Expr : Node_Id;
      Typ  : Entity_Id;
      Subp : Entity_Id := Empty)
   is
      W : constant Entity_Id := First_Subtype_Wrapper (Typ);

      function Check_Node (N : Node_Id) return Traverse_Result;
      --  Report an error if N is the conversion of a value that depends on the
      --  current instance or on a formal.

      function Is_Descendant_Value (Val : Node_Id) return Boolean;
      --  True if Val, of type Typ, is of the type of the descendant when the
      --  aspect is inherited: a formal, or the result of a primitive function.

      ----------------
      -- Check_Node --
      ----------------

      function Check_Node (N : Node_Id) return Traverse_Result is
         Val : Node_Id;

      begin
         if not Is_Optional_Aggregate (N)
           or else No (Etype (N))
           or else Base_Type (Etype (N)) /= W
         then
            return OK;
         end if;

         --  (_p => new T'(Val)), see Resolve_Optional_Conversion

         Val := Expression (First (Component_Associations (N)));

         if Nkind (Val) /= N_Allocator
           or else Nkind (Expression (Val)) /= N_Qualified_Expression
         then
            return OK;
         end if;

         Val := Expression (Expression (Val));

         if Is_Descendant_Value (Val) then
            Error_Msg_NE
              ("value of type & cannot be converted to an optional object in "
               & "a class-wide aspect", Val, Typ);

            if Present (Subp) then
               Error_Msg_Sloc := Sloc (Subp);
               Error_Msg_NE
                 ("\\it is of a descendant type in the aspect inherited by &#",
                  Val, Subp);
            else
               Error_Msg_NE
                 ("\\it is of a descendant type when the aspect is inherited",
                  Val, Typ);
            end if;

            Error_Msg_NE
              ("\\use a function with a parameter of type &, or an aspect "
               & "that is not class-wide", Val, Typ);

            --  Avoid other errors where the expression is analyzed again

            Rewrite (N, Make_Null (Sloc (N)));
            Set_Etype (N, W);
            return Skip;
         end if;

         return OK;
      end Check_Node;

      -------------------------
      -- Is_Descendant_Value --
      -------------------------

      function Is_Descendant_Value (Val : Node_Id) return Boolean is
      begin
         case Nkind (Val) is
            when N_Qualified_Expression =>
               return Is_Descendant_Value (Expression (Val));

            when N_Attribute_Reference =>
               return Attribute_Name (Val) = Name_Result
                 or else (Attribute_Name (Val) = Name_Old
                           and then Is_Descendant_Value (Prefix (Val)));

            when N_Function_Call =>
               return Is_Entity_Name (Name (Val))
                 and then Is_Dispatching_Operation (Entity (Name (Val)))
                 and then Has_Controlling_Result (Entity (Name (Val)));

            when others =>
               return Is_Entity_Name (Val)
                 and then Present (Entity (Val))
                 and then Is_Formal (Entity (Val));
         end case;
      end Is_Descendant_Value;

      procedure Check_Nodes is new Traverse_Proc (Check_Node);

   --  Start of processing for Check_Class_Wide_Conversions

   begin
      if Null_Inclusions_Used and then Present (W) then
         Check_Nodes (Expr);
      end if;
   end Check_Class_Wide_Conversions;

   -----------------------------------
   -- Check_Inherited_Optional_Call --
   -----------------------------------

   function Check_Inherited_Optional_Call
     (N    : Node_Id;
      Subp : Entity_Id) return Boolean
   is
      Actual : Node_Id;
      Called : constant Entity_Id := Called_Subprogram (Subp);
      F      : Entity_Id;
      OK     : Boolean := True;
      P      : Entity_Id;

      Is_Call : constant Boolean := Nkind (N) in N_Subprogram_Call;
      --  False for an Access attribute

      procedure Check (Nod : Node_Id; E1, E2 : Entity_Id);
      --  E1 and E2 are a formal, or the result, of Subp and Called. If their
      --  types are different optional wrappers, or anonymous access types
      --  designating them, with different representations, report it on Nod
      --  and clear OK.

      -----------
      -- Check --
      -----------

      procedure Check (Nod : Node_Id; E1, E2 : Entity_Id) is
         D1 : Entity_Id := Etype (E1);
         D2 : Entity_Id := Etype (E2);

      begin
         if Ekind (D1) = E_Anonymous_Access_Type
           and then Ekind (D2) = E_Anonymous_Access_Type
         then
            D1 := Designated_Type (D1);
            D2 := Designated_Type (D2);
         end if;

         if not Is_Optional_Type (D1)
           or else not Is_Optional_Type (D2)
           or else Base_Type (D1) = Base_Type (D2)
         then
            return;
         end if;

         declare
            Reason : constant String :=
              Representation_Difference (Base_Type (D1), Base_Type (D2));

         begin
            if Reason = "" then
               return;
            end if;

            OK := False;

            if not Is_Formal (E1) then
               Error_Msg_NE
                 ("result of inherited subprogram & cannot be used", Nod,
                  Called);
            elsif Is_Call then
               Error_Msg_Node_2 := Called;
               Error_Msg_NE
                 ("actual for & cannot be passed to inherited subprogram &",
                  Nod, E1);
            else
               Error_Msg_Node_2 := Called;
               Error_Msg_NE
                 ("formal & of inherited subprogram & cannot be used", Nod,
                  E1);
            end if;

            Error_Msg_Node_2 := First_Subtype (Optional_Value_Type (D2));
            Error_Msg_NE
              ("\\" & Reason, Nod, First_Subtype (Optional_Value_Type (D1)));
         end;
      end Check;

   --  Start of processing for Check_Inherited_Optional_Call

   begin
      if No (Called) then
         return True;
      end if;

      if Ekind (Subp) = E_Function then
         Check (N, Subp, Called);
      end if;

      F      := First_Formal (Subp);
      P      := First_Formal (Called);
      Actual := (if Is_Call then First_Actual (N) else Empty);
      while Present (F) and then Present (P) loop
         if not Is_Call then
            Check (N, F, P);

         --  The representation does not matter for null, nor for a default
         --  expression, which is of the type of the parent.

         elsif Present (Actual)
           and then not (Ekind (F) = E_In_Parameter
                          and then
                            (Is_Null_Actual (Actual)
                              or else (Is_Optional_Type (Etype (Actual))
                                        and then Base_Type (Etype (Actual)) =
                                                 Base_Type (Etype (P)))))
         then
            Check (Actual, F, P);
         end if;

         Next_Formal (F);
         Next_Formal (P);

         if Present (Actual) then
            Next_Actual (Actual);
         end if;
      end loop;

      return OK;
   end Check_Inherited_Optional_Call;

   -------------------------------------
   -- Check_Inherited_Optional_Result --
   -------------------------------------

   procedure Check_Inherited_Optional_Result
     (N    : Node_Id;
      Subp : Entity_Id)
   is
      Called : constant Entity_Id := Inherited_Optional_Result (Subp);

   begin
      if No (Called)
        or else Is_Empty_List
                  (Make_Inherited_Optional_Checks
                     (N, Etype (Subp), Etype (Called)))
      then
         return;
      end if;

      --  The result of a function with formals of mode out or in out is in a
      --  temporary, followed by the copies back (see Exp_Ch6.Insert_Post_Call_
      --  Actions): check it there.

      if Nkind (N) = N_Expression_With_Actions
        and then Is_Entity_Name (Expression (N))
      then
         Insert_List_After_And_Analyze
           (Last (Actions (N)),
            Make_Inherited_Optional_Checks
              (Expression (N), Etype (Subp), Etype (Called)));
         return;
      end if;

      --  The call is resolved and expanded, and must not be analyzed again

      if not Side_Effect_Free (N) then
         Set_Analyzed (N);
         Remove_Side_Effects (N);
      end if;

      Insert_Actions
        (N,
         Make_Inherited_Optional_Checks (N, Etype (Subp), Etype (Called)));
   end Check_Inherited_Optional_Result;

   ------------------------------------
   -- Check_Null_Exclusion_Supported --
   ------------------------------------

   procedure Check_Null_Exclusion_Supported (N : Node_Id; Mark : Node_Id) is
   begin
      if Null_Inclusions_Used
        and then Is_Entity_Name (Mark)
        and then Present (Entity (Mark))
        and then Is_Type (Entity (Mark))
        and then Is_Optional_Type (Entity (Mark))
      then
         Error_Msg
           ("`NOT NULL` is not yet supported for an optional subtype in this "
            & "context", Sloc (Mark));
         Set_Entity (Mark, Any_Type);
         Set_Etype  (Mark, Any_Type);

         --  Avoid the errors for a type other than an access type

         if Nkind (N) = N_Access_To_Object_Definition then
            Set_Null_Excluding_Subtype (N, False);
         else
            Set_Null_Exclusion_Present (N, False);
         end if;
      end if;
   end Check_Null_Exclusion_Supported;

   -----------------------------------
   -- Check_Late_Optional_Predicate --
   -----------------------------------

   procedure Check_Late_Optional_Predicate (S : Entity_Id; N : Node_Id) is
      Elmt : Elmt_Id;
      E    : Entity_Id;

   begin
      if No (Bypassed_Subtypes) then
         return;
      end if;

      --  A subtype of S that is not frozen yet inherits the predicate

      Elmt := First_Elmt (Bypassed_Subtypes);
      while Present (Elmt) loop
         E := Node (Elmt);

         while Present (E) loop
            if E = S then
               Error_Msg_NE
                 ("predicate of & is not yet supported after use of the "
                  & "optional subtype with `NOT NULL` or a constraint", N, S);
               return;
            end if;

            E := Parent_Subtype (E);
         end loop;

         Next_Elmt (Elmt);
      end loop;
   end Check_Late_Optional_Predicate;

   --------------------------------
   -- Check_Boxed_Actual_Subtype --
   --------------------------------

   procedure Check_Boxed_Actual_Subtype (Actual : Node_Id; Formal : Entity_Id)
   is
      Parent : constant Entity_Id := Inherited_Optional_Formal (Formal);
      Typ    : constant Entity_Id := Etype (Formal);

   begin
      if Present (Parent)
        and then Is_Optional_Wrapper (Etype (Parent))
        and then Present (Optional_Scalar_Subtype (Etype (Parent)))
      then
         Error_Msg_NE
           ("actual for & of an inherited subprogram is not yet supported: "
            & "the constraint of the parent type would not be checked",
            Actual, Formal);

      elsif Is_Entry (Scope (Formal))
        and then Ekind (Formal) /= E_In_Parameter
        and then Is_Type (Typ)
        and then Is_Optional_Wrapper (Typ)
        and then Present (Etype (Actual))
        and then Is_Optional_Wrapper (Etype (Actual))
        and then not (Optional_Subtype_Within (Typ, Etype (Actual))
                       and then Optional_Subtype_Within (Etype (Actual), Typ))
      then
         Error_Msg_NE
           ("actual for entry formal & must have the same constraint (not yet "
            & "supported)", Actual, Formal);
      end if;
   end Check_Boxed_Actual_Subtype;

   ----------------------------
   -- Check_Optional_Actuals --
   ----------------------------

   procedure Check_Optional_Actuals
     (N       : Node_Id;
      Subp    : Entity_Id;
      Recheck : Boolean)
   is
      type Actual_Info is record
         Actual   : Node_Id   := Empty;
         Name     : Node_Id   := Empty;
         Formal   : Entity_Id := Empty;
         Root     : Entity_Id := Empty;
         Steps    : Elist_Id  := No_Elist;
         Writable : Boolean   := False;
         By_Copy  : Boolean   := False;
      end record;
      --  A name that an actual may denote (the actual itself, or one of its
      --  dependent names, see Collect_Dependent_Names), the actual, its
      --  formal, and the path from the stand-alone object of which the name
      --  denotes a part (Root, Empty if unknown) to the name: the selected
      --  components, indexed components, slices and dereferences of optional
      --  objects (in this order). By_Copy is set for an actual of mode in of
      --  an elementary type passed by copy (see Is_Passed_By_Copy), whose
      --  value is read before the call.

      type Actual_Array is array (Pos range <>) of Actual_Info;

      procedure Build_Path (Info : in out Actual_Info);
      --  Compute the components Root and Steps of Info

      function Cover (I, J : Actual_Info; K : Nat) return Boolean;
      --  True if the path of I is a prefix of the first K steps of the path
      --  of J (that is, I may denote the object denoted by these steps of J
      --  or an enclosing object), with the same root.

      function May_Match (S1, S2 : Node_Id) return Boolean;
      --  True if steps S1 and S2 of two paths may select the same part

      ----------------
      -- Build_Path --
      ----------------

      procedure Build_Path (Info : in out Actual_Info) is
         P     : Node_Id := Info.Name;
         E     : Entity_Id;
         Owner : Node_Id;

      begin
         Info.Steps := New_Elmt_List;

         loop
            case Nkind (P) is
               when N_Qualified_Expression
                  | N_Type_Conversion
                  | N_Unchecked_Type_Conversion
               =>
                  P := Expression (P);

               when N_Indexed_Component
                  | N_Selected_Component
                  | N_Slice
               =>
                  Prepend_Elmt (P, Info.Steps);
                  P := Prefix (P);

               when N_Explicit_Dereference =>
                  Owner := Optional_Deref_Owner (P);

                  if No (Owner) then
                     return;
                  end if;

                  Prepend_Elmt (P, Info.Steps);
                  P := Owner;

               when N_Expanded_Name
                  | N_Identifier
               =>
                  E := Entity (P);

                  if No (E) or else not Is_Object (E) then
                     return;

                  elsif Present (Renamed_Object (E))
                    and then Nkind (Renamed_Object (E)) in N_Subexpr
                  then
                     P := Renamed_Object (E);

                  else
                     Info.Root := E;
                     return;
                  end if;

               when others =>
                  return;
            end case;
         end loop;
      end Build_Path;

      -----------
      -- Cover --
      -----------

      function Cover (I, J : Actual_Info; K : Nat) return Boolean is
         E1 : Elmt_Id;
         E2 : Elmt_Id;

      begin
         if No (I.Root)
           or else I.Root /= J.Root
           or else List_Length (I.Steps) > K
         then
            return False;
         end if;

         E1 := First_Elmt (I.Steps);
         E2 := First_Elmt (J.Steps);
         while Present (E1) loop
            if not May_Match (Node (E1), Node (E2)) then
               return False;
            end if;

            Next_Elmt (E1);
            Next_Elmt (E2);
         end loop;

         return True;
      end Cover;

      ---------------
      -- May_Match --
      ---------------

      function May_Match (S1, S2 : Node_Id) return Boolean is
         X1 : Node_Id;
         X2 : Node_Id;

      begin
         if Nkind (S1) = N_Selected_Component
           and then Nkind (S2) = N_Selected_Component
         then
            return Chars (Selector_Name (S1)) = Chars (Selector_Name (S2));

         --  Indexes are taken as equal unless they are static and different

         elsif Nkind (S1) = N_Indexed_Component
           and then Nkind (S2) = N_Indexed_Component
         then
            X1 := First (Expressions (S1));
            X2 := First (Expressions (S2));
            while Present (X1) and then Present (X2) loop
               if Compile_Time_Known_Value (X1)
                 and then Compile_Time_Known_Value (X2)
                 and then Expr_Value (X1) /= Expr_Value (X2)
               then
                  return False;
               end if;

               Next (X1);
               Next (X2);
            end loop;
         end if;

         return True;
      end May_Match;

      --  Local variables

      Count : Nat := 0;
      A     : Node_Id;
      Elmt  : Elmt_Id;
      F     : Entity_Id;
      K     : Nat;
      Names : Elist_Id;
      Step  : Elmt_Id;

   --  Start of processing for Check_Optional_Actuals

   begin
      --  An optional object, or an object with optional parts (whose types
      --  are passed by reference), that is a component depending on a
      --  discriminant of a mutable object: the call could change the
      --  discriminant, overwriting the component while the formal exists
      --  (RM 3.7.2(4), erroneous in standard Ada, but here the formal would
      --  then designate storage through a pointer made of other data). The
      --  interference check does not cover this case: the pins protect the
      --  value designated by the optional object, not the object itself. A
      --  part of the value (an actual through the dereference) is pinned
      --  during the call and is not concerned.

      if Null_Inclusions_Used and then Comes_From_Source (N) then
         A := First_Actual (N);
         F := First_Formal (Subp);
         while Present (A) and then Present (F) loop
            Check_Boxed_Actual_Subtype (A, F);

            if Present (Etype (A))
              and then Is_Type (Etype (A))
              and then (Is_Optional_Wrapper (Etype (A))
                         or else Has_Optional_Component (Etype (A)))
              and then Is_Object_Reference (A)
              and then Is_Dependent_Component_Of_Mutable_Object (A)
            then
               Error_Msg_NE
                 ("actual for & is a component depending on a discriminant "
                  & "of a mutable object, with optional parts", A, F);
               Error_Msg_N
                 ("\the call could change the discriminant while the formal "
                  & "exists, overwriting the component (and releasing its "
                  & "optional parts)", A);
               Error_Msg_N
                 ("\declare the object with a discriminant constraint, or "
                  & "pass a copy of the component", A);
            end if;

            Next_Actual (A);
            Next_Formal (F);
         end loop;

         --  A part of the value of an optional object passed for an
         --  explicitly aliased formal of a function whose result may hold an
         --  access value designating it (a reference type with an access
         --  discriminant, for example): the result could be kept while the
         --  value is released. Allowed only if the result is used at once as
         --  the prefix of a selected component (implicit dereference), the
         --  value being pinned for the statement.

         if Nkind (N) = N_Function_Call
           and then Has_Access_Values (Etype (Subp))
           and then not (Nkind (Parent (N)) = N_Selected_Component
                          and then Prefix (Parent (N)) = N)
         then
            A := First_Actual (N);
            F := First_Formal (Subp);
            while Present (A) and then Present (F) loop
               if Is_Aliased (F)
                 and then Has_Dependent_Optional_Dereference (A)
               then
                  Error_Msg_NE
                    ("actual for aliased formal & cannot be part of an "
                     & "optional object", A, F);
                  Error_Msg_N
                    ("\the result of the call could designate it after it "
                     & "is released", A);
               end if;

               Next_Actual (A);
               Next_Formal (F);
            end loop;
         end if;
      end if;

      --  Nothing more to do unless an actual goes through the dereference
      --  of an optional object.

      A := First_Actual (N);
      while Present (A) loop
         if Has_Dependent_Optional_Dereference (A) then
            Count := Count + 1;
         end if;

         Next_Actual (A);
      end loop;

      if Count = 0 then
         return;
      end if;

      --  The number of names that the actuals may denote

      Count := 0;
      A     := First_Actual (N);
      while Present (A) loop
         Names := New_Elmt_List;
         Collect_Dependent_Names (A, Names);
         Count := Count + List_Length (Names);
         Next_Actual (A);
      end loop;

      declare
         Info : Actual_Array (1 .. Count);

      begin
         --  Paths of the names

         Count := 0;
         A     := First_Actual (N);
         F     := First_Formal (Subp);
         while Present (A) and then Present (F) loop
            Names := New_Elmt_List;
            Collect_Dependent_Names (A, Names);

            Elmt := First_Elmt (Names);
            while Present (Elmt) loop
               Count := Count + 1;
               Info (Count).Actual   := A;
               Info (Count).Name     := Node (Elmt);
               Info (Count).Formal   := F;
               Info (Count).Writable := Ekind (F) /= E_In_Parameter;
               Info (Count).By_Copy  := Is_Passed_By_Copy (F);
               Build_Path (Info (Count));

               Next_Elmt (Elmt);
            end loop;

            Next_Actual (A);
            Next_Formal (F);
         end loop;

         --  A name J of an actual reaches a part of the value of an optional
         --  object denoted by the first K steps of its path; a name I of
         --  another actual denotes that object or an enclosing one. The name
         --  J of an actual passed by copy is not a concern: its value is read
         --  before the call.

         for J in 1 .. Count loop
            K    := 0;
            Step := First_Elmt (Info (J).Steps);
            while Present (Step) and then not Info (J).By_Copy loop
               if Nkind (Node (Step)) = N_Explicit_Dereference then
                  for I in 1 .. Count loop
                     if Info (I).Actual /= Info (J).Actual
                       and then (Info (I).Writable or else Info (J).Writable)
                       and then Cover (Info (I), Info (J), K)
                     then
                        --  (the protected object of an internal call of a
                        --  protected subprogram is passed as the actual of
                        --  a formal made by the compiler)

                        if Comes_From_Source (Info (I).Formal) then
                           Error_Msg_Node_2 := Info (I).Formal;
                           Error_Msg_NE
                             ("actual for & is part of an optional object "
                              & "that is (part of) the actual for &",
                              Info (J).Actual, Info (J).Formal);
                        else
                           Error_Msg_NE
                             ("actual for & is part of an optional object "
                              & "that is (part of) the protected object of "
                              & "the call",
                              Info (J).Actual, Info (J).Formal);
                        end if;
                        Error_Msg_N
                          ("\the call could release it while the formal "
                           & "exists", Info (J).Actual);
                        return;
                     end if;
                  end loop;
               end if;

               K := K + 1;
               Next_Elmt (Step);
            end loop;
         end loop;

         --  Actuals of N have been evaluated before the others: check again
         --  the optional objects in the names of the latter.

         if Recheck then
            A := First_Actual (N);
            F := First_Formal (Subp);
            while Present (A) and then Present (F) loop
               if Is_Risky_Actual (A, F) then
                  Recheck_Optional_Dereferences (A);
               end if;

               Next_Actual (A);
               Next_Formal (F);
            end loop;
         end if;
      end;
   end Check_Optional_Actuals;

   ------------------------------
   -- Check_Optional_Attribute --
   ------------------------------

   function Check_Optional_Attribute
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean
   is
      Attr : constant Attribute_Id := Get_Attribute_Id (Attribute_Name (N));

   begin
      if not Null_Inclusions_Used or else not Comes_From_Source (N) then
         return True;
      end if;

      --  The attributes of the values have been dealt with by Use_Optional_
      --  Value_Prefix, unless the subtype has a predicate of its own, which
      --  would be lost.

      if Is_Optional_Image_Or_Value (N) then
         return True;

      elsif Is_Value_Attribute (Attr)
        and then Is_Entity_Name (Prefix (N))
        and then Present (Entity (Prefix (N)))
        and then Is_Type (Entity (Prefix (N)))
        and then Is_Inline_Optional (Entity (Prefix (N)))
        and then Has_Predicates (Entity (Prefix (N)))
        and then not In_Instance
      then
         Error_Msg_Name_1 := Attribute_Name (N);
         Error_Msg_N
           ("attribute % is not yet supported for an optional subtype with a "
            & "predicate", N);
         return False;

      --  A type declared with a null inclusion: the other attributes, except
      --  those that describe the objects

      elsif Is_Entity_Name (Prefix (N))
        and then Present (Entity (Prefix (N)))
        and then Is_Type (Entity (Prefix (N)))
        and then Is_Inline_Optional (Entity (Prefix (N)))
        and then Present (Declared_Optional_Type (Entity (Prefix (N))))
        and then not In_Instance
        and then Attr not in Attribute_Alignment
                           | Attribute_Max_Size_In_Storage_Elements
                           | Attribute_Object_Size
                           | Attribute_Size
                           | Attribute_Value_Size
      then
         Error_Msg_Name_1 := Attribute_Name (N);
         Error_Msg_N
           ("attribute % is not yet supported for a type that includes null",
            N);
         return False;
      end if;

      case Attr is
         when Attribute_Access
            | Attribute_Unchecked_Access
            | Attribute_Unrestricted_Access
         =>
            if Has_Dependent_Optional_Dereference (Prefix (N)) then
               Error_Msg_N
                 ("cannot take access of part of optional object",
                  Prefix (N));
               return False;
            end if;

         when Attribute_Image
            | Attribute_Img
            | Attribute_Input
            | Attribute_Output
            | Attribute_Put_Image
            | Attribute_Read
            | Attribute_Wide_Image
            | Attribute_Wide_Wide_Image
            | Attribute_Write
         =>
            if not In_Instance
              and then Present (Typ)
              and then Is_Type (Typ)
              and then Has_Default_Optional_Part (Typ, Attr)
            then
               Error_Msg_Name_1 := Attribute_Name (N);

               if Is_Optional_Type (Typ) then
                  Error_Msg_N
                    ("attribute % is not yet supported for optional objects",
                     N);
               else
                  Error_Msg_NE
                    ("attribute % is not yet supported for type & with "
                     & "optional components", N, Typ);
               end if;

               return False;
            end if;

         when others =>
            null;
      end case;

      return True;
   end Check_Optional_Attribute;

   -------------------------------
   -- Check_Optional_Completion --
   -------------------------------

   procedure Check_Optional_Completion (Inc_T : Entity_Id; N : Node_Id) is
      W : constant Entity_Id := Optional_Wrapper (Inc_T);

   begin
      --  The error is reported at the first null inclusion of the type, which
      --  is the location of the wrapper.

      case Nkind (N) is
         when N_Private_Extension_Declaration
            | N_Private_Type_Declaration
         =>
            Error_Msg
              ("null inclusion is not yet supported for private types",
               Sloc (W));

         when N_Task_Type_Declaration =>
            Error_Msg
              ("null inclusion is not yet supported for task types", Sloc (W));

         when N_Protected_Type_Declaration =>
            Error_Msg
              ("null inclusion is not yet supported for protected types",
               Sloc (W));

         --  Full type declarations are checked after their analysis, see
         --  Complete_Optional_Wrapper.

         when others =>
            null;
      end case;
   end Check_Optional_Completion;

   --------------------------------
   -- Check_Optional_Conformance --
   --------------------------------

   procedure Check_Optional_Conformance (Designator : Entity_Id) is
      type Match is (Same, Null_Inclusion, Different);

      function Compare (T1, T2 : Entity_Id) return Match;
      --  Compare the types of corresponding formals or results

      -------------
      -- Compare --
      -------------

      function Compare (T1, T2 : Entity_Id) return Match is
      begin
         if Base_Type (T1) = Base_Type (T2) then
            return Same;

         elsif Is_Optional_Type (T1)
           and then not Is_Optional_Type (T2)
           and then Base_Type (Optional_Value_Type (T1)) = Base_Type (T2)
         then
            return Null_Inclusion;

         elsif Is_Optional_Type (T2)
           and then not Is_Optional_Type (T1)
           and then Base_Type (Optional_Value_Type (T2)) = Base_Type (T1)
         then
            return Null_Inclusion;

         else
            return Different;
         end if;
      end Compare;

      --  Local variables

      E      : Entity_Id;
      F1     : Entity_Id;
      F2     : Entity_Id;
      Found  : Boolean;
      Formal : Entity_Id;
      Result : Boolean;

   --  Start of processing for Check_Optional_Conformance

   begin
      E := Current_Entity (Designator);
      while Present (E) loop
         if E /= Designator
           and then Scope (E) = Scope (Designator)
           and then Ekind (E) = Ekind (Designator)
           and then not Has_Completion (E)
         then
            Found  := True;
            Formal := Empty;
            Result := False;
            F1     := First_Formal (E);
            F2     := First_Formal (Designator);

            while Found and then Present (F1) and then Present (F2) loop
               if Ekind (F1) /= Ekind (F2) then
                  Found := False;
               else
                  case Compare (Etype (F1), Etype (F2)) is
                     when Same =>
                        null;
                     when Null_Inclusion =>
                        if No (Formal) then
                           Formal := F2;
                        end if;
                     when Different =>
                        Found := False;
                  end case;
               end if;

               Next_Formal (F1);
               Next_Formal (F2);
            end loop;

            Found := Found and then No (F1) and then No (F2);

            if Found and then Ekind (E) = E_Function then
               case Compare (Etype (E), Etype (Designator)) is
                  when Same =>
                     null;
                  when Null_Inclusion =>
                     Result := True;
                  when Different =>
                     Found := False;
               end case;
            end if;

            if Found and then (Present (Formal) or else Result) then
               Error_Msg_Sloc := Sloc (E);
               Error_Msg_N
                 ("not fully conformant with declaration#", Designator);

               if Present (Formal) then
                  Error_Msg_NE
                    ("\null inclusion for & does not match", Designator,
                     Formal);
               else
                  Error_Msg_N
                    ("\null inclusion of result does not match", Designator);
               end if;

               return;
            end if;
         end if;

         E := Homonym (E);
      end loop;
   end Check_Optional_Conformance;

   -----------------------------
   -- Check_Optional_Equality --
   -----------------------------

   procedure Check_Optional_Equality (Designator : Entity_Id) is
      Formal : Entity_Id;

   begin
      if Null_Inclusions_Used
        and then Comes_From_Source (Designator)
        and then Chars (Designator) in Name_Op_Eq | Name_Op_Ne
      then
         Formal := First_Formal (Designator);
         while Present (Formal) loop
            if Present (Etype (Formal))
              and then Is_Type (Etype (Formal))
              and then Is_Optional_Type (Etype (Formal))
            then
               Error_Msg_N
                 ("user-defined equality on optional objects is not yet "
                  & "supported", Designator);
               return;
            end if;

            Next_Formal (Formal);
         end loop;

         --  The predefined equality would be chosen for "/=" and for optional
         --  operands.

         if Ekind (Designator) = E_Function
           and then Is_Optional_Type (Etype (Designator))
           and then Base_Type (Type_Without_Null (Etype (Designator))) =
                    Standard_Boolean
         then
            Error_Msg_N
              ("user-defined equality with an optional result is not yet "
               & "supported", Designator);
         end if;
      end if;
   end Check_Optional_Equality;

   ----------------------------------
   -- Check_Optional_Instantiation --
   ----------------------------------

   procedure Check_Optional_Instantiation (N : Node_Id; Gen_Unit : Entity_Id)
   is
      function Has_Optional_Part (T : Entity_Id) return Boolean;
      --  True if T is an optional wrapper type or has a subcomponent of an
      --  optional wrapper type (looking at the full view of a private type)

      function May_Fit_In_Address (T : Entity_Id) return Boolean;
      --  T has an optional part. False if T is known to be larger than an
      --  address: its size is known and larger, or a lower bound of its size
      --  is larger (the sum of the minimum sizes of the components outside
      --  of variant parts, see Min_Size).

      function Min_Size (T : Entity_Id) return Uint;
      --  Return a lower bound of the size in bits of an object of type T (0
      --  if nothing is known): the RM size of an elementary type, the size of
      --  an address for an optional wrapper, the number of components times
      --  the minimum size of the component type for a constrained array type
      --  with static bounds, the sum of the minimum sizes of the components
      --  that are not in a variant part for a record type.

      -----------------------
      -- Has_Optional_Part --
      -----------------------

      function Has_Optional_Part (T : Entity_Id) return Boolean is
         U : constant Entity_Id := Underlying_Type (T);
      begin
         return Present (U)
           and then (Is_Optional_Wrapper (U)
                      or else Has_Optional_Component (Base_Type (U)));
      end Has_Optional_Part;

      ------------------------
      -- May_Fit_In_Address --
      ------------------------

      function May_Fit_In_Address (T : Entity_Id) return Boolean is
         U : constant Entity_Id := Underlying_Type (T);
      begin
         if Known_Static_Esize (U) then
            return Esize (U) <= System_Address_Size;
         else
            return Min_Size (U) <= System_Address_Size;
         end if;
      end May_Fit_In_Address;

      --------------
      -- Min_Size --
      --------------

      function Min_Size (T : Entity_Id) return Uint is
         U     : constant Entity_Id := Underlying_Type (T);
         Comp  : Entity_Id;
         Decl  : Node_Id;
         Indx  : Node_Id;
         Len   : Uint := Uint_1;
         Total : Uint := Uint_0;

      begin
         if No (U) then
            return Uint_0;

         elsif Is_Optional_Wrapper (U) then
            return UI_From_Int (System_Address_Size);

         elsif Is_Elementary_Type (U) then
            if Known_Static_RM_Size (U) then
               return RM_Size (U);
            else
               return Uint_0;
            end if;

         elsif Is_Array_Type (U)
           and then Is_Constrained (U)
           and then Compile_Time_Known_Bounds (U)
         then
            Indx := First_Index (U);
            while Present (Indx) loop
               Len :=
                 Len * UI_Max (Uint_0,
                         Expr_Value (Type_High_Bound (Etype (Indx)))
                           - Expr_Value (Type_Low_Bound (Etype (Indx))) + 1);
               Next_Index (Indx);
            end loop;

            return Len * Min_Size (Component_Type (U));

         elsif Is_Record_Type (U) then
            Comp := First_Component_Or_Discriminant (U);
            while Present (Comp) loop
               Decl := Parent (Comp);

               --  The components of a variant part may overlap

               if not (Nkind (Decl) = N_Component_Declaration
                        and then Nkind (Parent (Parent (Decl))) = N_Variant)
               then
                  Total := Total + Min_Size (Etype (Comp));
               end if;

               Next_Component_Or_Discriminant (Comp);
            end loop;

            return Total;
         end if;

         return Uint_0;
      end Min_Size;

      --  Local variables

      Act      : Node_Id;
      Assoc    : Node_Id;
      Is_TA    : Boolean;
      Typ      : Entity_Id;
      Unit_Nam : Unit_Name_Type;

   --  Start of processing for Check_Optional_Instantiation

   begin
      if not Null_Inclusions_Used
        or else No (Gen_Unit)
        or else not Is_Compilation_Unit (Gen_Unit)
        or else not In_Internal_Unit (Gen_Unit)

        --  Instances in the instance of a library unit (GNAT.Table uses
        --  GNAT.Dynamic_Tables): the outer instance is rejected

        or else (In_Instance and then In_Internal_Unit (N))
      then
         return;
      end if;

      Unit_Nam := Unit_Name (Get_Source_Unit (Gen_Unit));
      Get_Name_String (Unit_Nam);

      if Name_Buffer (1 .. Name_Len) not in "ada.direct_io%s"
                                          | "ada.sequential_io%s"
                                          | "ada.storage_io%s"
                                          | "ada.task_attributes%s"
                                          | "ada.containers.bounded_holders%s"
                                          | "gnat.dynamic_tables%s"
                                          | "gnat.table%s"
      then
         return;
      end if;

      --  Ada.Task_Attributes stores a value that fits in an address in the
      --  task control block by unchecked conversion, other values in an
      --  object allocated by an allocator.

      Is_TA := Name_Buffer (1 .. Name_Len) = "ada.task_attributes%s";

      Assoc := First (Generic_Associations (N));
      while Present (Assoc) loop
         if Nkind (Assoc) = N_Generic_Association then
            Act := Explicit_Generic_Actual_Parameter (Assoc);

            --  A class-wide type: a descendant may have optional parts
            --  (review5 F3). Not for Ada.Task_Attributes, whose formal type
            --  is definite.

            if Present (Act)
              and then Is_Entity_Name (Act)
              and then Present (Entity (Act))
              and then Is_Type (Entity (Act))
              and then Is_Class_Wide_Type (Entity (Act))
              and then not Is_TA
            then
               Error_Msg_Node_2 := Gen_Unit;
               Error_Msg_NE
                 ("class-wide type & cannot be the actual of an instance of &"
                  & " in a program with optional objects", Act, Entity (Act));
               Error_Msg_N
                 ("\the instance would copy the internal pointer of the "
                  & "optional objects of a descendant", Act);

            elsif Present (Act)
              and then Is_Entity_Name (Act)
              and then Present (Entity (Act))
              and then Is_Type (Entity (Act))
              and then Has_Optional_Part (Entity (Act))
            then
               Typ := Entity (Act);

               if not Is_TA or else May_Fit_In_Address (Typ) then
                  if Is_Optional_Wrapper (Underlying_Type (Typ)) then
                     Error_Msg_NE
                       ("optional object type cannot be the actual of an "
                        & "instance of &", Act, Gen_Unit);
                  else
                     Error_Msg_Node_2 := Gen_Unit;
                     Error_Msg_NE
                       ("type & with optional components cannot be the "
                        & "actual of an instance of &", Act, Typ);
                  end if;

                  Error_Msg_N
                    ("\the instance would copy the internal pointer of the "
                     & "optional objects", Act);
               end if;
            end if;
         end if;

         Next (Assoc);
      end loop;
   end Check_Optional_Instantiation;

   -----------------------------
   -- Check_Optional_Renaming --
   -----------------------------

   procedure Check_Optional_Renaming (N : Node_Id) is
   begin
      if Null_Inclusions_Used
        and then (Comes_From_Source (N)
                   or else Present (Corresponding_Generic_Association (N)))
        and then (Has_Dependent_Optional_Dereference (Name (N))
                   or else Is_Inline_Value (Name (N)))
      then
         Error_Msg_N ("cannot rename part of optional object", Name (N));
      end if;
   end Check_Optional_Renaming;

   ----------------------------
   -- Check_Out_Formal_Value --
   ----------------------------

   procedure Check_Out_Formal_Value (N, Opt : Node_Id; Typ : Entity_Id) is
      Loc : constant Source_Ptr := Sloc (N);

   begin
      if not Expander_Active
        or else not Is_Actual_In_Out_Parameter (N)
        or else not Is_Part_Of_Out_Formal (Opt)
        or else Range_Checks_Suppressed (Typ)
      then
         return;
      end if;

      Insert_Action (N,
        Make_Raise_Constraint_Error (Loc,
          Condition =>
            Make_And_Then (Loc,
              Left_Opnd  => Make_Inline_Has (New_Copy_Tree (Opt)),
              Right_Opnd =>
                Make_Not_In (Loc,
                  Left_Opnd  =>
                    Make_Type_Conversion (Loc,
                      Subtype_Mark => New_Occurrence_Of (Base_Type (Typ), Loc),
                      Expression   =>
                        Make_Inline_Value
                          (New_Copy_Tree (Opt), Checked => False)),
                  Right_Opnd =>
                    Make_Range (Loc,
                      Low_Bound  =>
                        Make_Attribute_Reference (Loc,
                          Prefix         => New_Occurrence_Of (Typ, Loc),
                          Attribute_Name => Name_First),
                      High_Bound =>
                        Make_Attribute_Reference (Loc,
                          Prefix         => New_Occurrence_Of (Typ, Loc),
                          Attribute_Name => Name_Last)))),
          Reason    => CE_Range_Check_Failed));
   end Check_Out_Formal_Value;

   ------------------------
   -- Check_Wrapped_Type --
   ------------------------

   function Check_Wrapped_Type
     (Typ       : Entity_Id;
      Loc       : Source_Ptr;
      Inline_OK : Boolean := True) return Boolean
   is
      procedure Error (Msg : String);
      --  Post error message Msg at Loc

      -----------
      -- Error --
      -----------

      procedure Error (Msg : String) is
      begin
         Error_Msg (Msg, Loc);
      end Error;

   --  Start of processing for Check_Wrapped_Type

   begin
      if Is_Optional_Type (Typ) then
         Error ("null inclusion not allowed for subtype that includes null");

      --  The values of the private type include a null of their own

      elsif Is_Private_Type (Typ)
        and then Is_Inline_Optional (Implementation_Base_Type (Typ))
      then
         Error
           ("null inclusion is not yet supported for a type whose full "
            & "view includes null");

      elsif Is_Class_Wide_Type (Typ) then
         Error ("null inclusion is not yet supported for class-wide types");

      elsif Is_Interface (Typ) then
         Error ("null inclusion is not yet supported for interface types");

      --  A specific tagged type (including a controlled type): the value is
      --  copied, finalized and compared as a value of the specific type,
      --  whose tag is always that of the type (the block is allocated by
      --  "new T'(V)"). An abstract type has no values.

      elsif Is_Tagged_Type (Typ) and then Is_Abstract_Type (Typ) then
         Error ("null inclusion is not allowed for abstract types");

      --  A formal incomplete type has no full view whose objects could be
      --  allocated in the template

      elsif Is_Incomplete_Type (Typ) and then Is_Generic_Type (Typ) then
         Error ("null inclusion is not supported for formal incomplete types");

      --  The kind of an incomplete type is known only when it is completed

      elsif Is_Incomplete_Type (Typ) and then No (Full_View (Typ)) then
         return True;

      elsif Is_Task_Type (Typ) then
         Error ("null inclusion is not yet supported for task types");

      elsif Is_Protected_Type (Typ) then
         Error ("null inclusion is not yet supported for protected types");

      elsif Is_Access_Type (Typ) then
         Error ("null inclusion is not yet supported for access types");

      elsif Inline_OK and then Is_Inline_Candidate (Typ) then
         return True;

      elsif Is_Elementary_Type (Typ) then
         Error ("null inclusion is not yet supported for elementary types");

      elsif Is_Limited_Type (Typ) then
         Error ("null inclusion is not yet supported for limited types");

      --  A private type (untagged and nonlimited, including a formal private
      --  type of a generic unit) needs only allocation, copy, finalization
      --  and equality of its values, available with the partial view. The
      --  full view of a private type declared in another unit may be
      --  elementary (where the partial view is seen, Typ is not elementary):
      --  the value is then also held in a block, like a composite value.

      elsif not Is_Record_Type (Typ)
        and then not Is_Array_Type (Typ)
        and then not Is_Private_Type (Typ)
      then
         Error ("null inclusion is not yet supported for this type");

      else
         return True;
      end if;

      return False;
   end Check_Wrapped_Type;

   -----------------------------
   -- Collect_Dependent_Names --
   -----------------------------

   procedure Collect_Dependent_Names (N : Node_Id; Names : Elist_Id) is
      function Is_Conditional (Nod : Node_Id) return Boolean;
      --  True if Nod is a conditional or declare expression, possibly
      --  expanded already

      function Rebuild (Nam, Inner, Dep : Node_Id) return Node_Id;
      --  Nam is a name whose prefix chain reaches the conditional or declare
      --  expression Inner. Return a copy of the chain of selected components,
      --  indexed components and slices of Nam, in which Inner is replaced by
      --  Dep, one of the expressions it may denote (the qualifications and
      --  conversions of the chain are dropped). The result is only used to
      --  examine the path of the name, it is not analyzed.

      --------------------
      -- Is_Conditional --
      --------------------

      function Is_Conditional (Nod : Node_Id) return Boolean is
      begin
         return Nkind (Nod) in N_Case_Expression
                             | N_Expression_With_Actions
                             | N_If_Expression
           or else (Is_Rewrite_Substitution (Nod)
                     and then Nkind (Original_Node (Nod)) in
                                N_Case_Expression
                              | N_Expression_With_Actions
                              | N_If_Expression);
      end Is_Conditional;

      -------------
      -- Rebuild --
      -------------

      function Rebuild (Nam, Inner, Dep : Node_Id) return Node_Id is
         Loc : constant Source_Ptr := Sloc (Nam);
      begin
         --  (a copy of Dep: the parent of Dep must not change, Dep may be a
         --  member of the list of the dependent expressions of Inner)

         if Nam = Inner then
            return New_Copy_Tree (Dep);
         end if;

         case Nkind (Nam) is
            when N_Selected_Component =>
               return
                 Make_Selected_Component (Loc,
                   Prefix        => Rebuild (Prefix (Nam), Inner, Dep),
                   Selector_Name => New_Copy (Selector_Name (Nam)));

            when N_Indexed_Component =>
               return
                 Make_Indexed_Component (Loc,
                   Prefix      => Rebuild (Prefix (Nam), Inner, Dep),
                   Expressions => New_Copy_List (Expressions (Nam)));

            when N_Slice =>
               return
                 Make_Slice (Loc,
                   Prefix         => Rebuild (Prefix (Nam), Inner, Dep),
                   Discrete_Range => New_Copy (Discrete_Range (Nam)));

            when others =>
               return Rebuild (Expression (Nam), Inner, Dep);
         end case;
      end Rebuild;

      --  Local variables

      Alt   : Node_Id;
      Elmt  : Elmt_Id;
      Inner : Node_Id;
      P     : Node_Id := N;
      Sub   : Elist_Id;

   --  Start of processing for Collect_Dependent_Names

   begin
      loop
         --  A conditional or declare expression that has been expanded
         --  (for example into Cnn.all, Cnn designating the value of the
         --  selected dependent expression)

         if Is_Rewrite_Substitution (P)
           and then Nkind (Original_Node (P)) in N_Case_Expression
                                               | N_Expression_With_Actions
                                               | N_If_Expression
         then
            P := Original_Node (P);
         end if;

         case Nkind (P) is
            when N_Qualified_Expression
               | N_Type_Conversion
               | N_Unchecked_Type_Conversion
            =>
               P := Expression (P);

            when N_Expression_With_Actions =>
               P := Expression (P);

            when N_If_Expression =>
               Alt := Next (First (Expressions (P)));
               while Present (Alt) loop
                  Collect_Dependent_Names (Alt, Names);
                  Next (Alt);
               end loop;

               return;

            when N_Case_Expression =>
               Alt := First (Alternatives (P));
               while Present (Alt) loop
                  Collect_Dependent_Names (Expression (Alt), Names);
                  Next (Alt);
               end loop;

               return;

            --  A name whose prefix is (a qualification or conversion of) a
            --  conditional or declare expression: the names it may denote
            --  are made of each of the names that this expression may denote
            --  followed by the rest of the name.

            when N_Indexed_Component
               | N_Selected_Component
               | N_Slice
            =>
               Inner := Prefix (P);

               while Nkind (Inner) in N_Indexed_Component
                                    | N_Qualified_Expression
                                    | N_Selected_Component
                                    | N_Slice
                                    | N_Type_Conversion
                                    | N_Unchecked_Type_Conversion
                 and then not Is_Conditional (Inner)
               loop
                  if Nkind (Inner) in N_Qualified_Expression
                                    | N_Type_Conversion
                                    | N_Unchecked_Type_Conversion
                  then
                     Inner := Expression (Inner);
                  else
                     Inner := Prefix (Inner);
                  end if;
               end loop;

               if Is_Conditional (Inner) then
                  Sub := New_Elmt_List;
                  Collect_Dependent_Names (Inner, Sub);

                  Elmt := First_Elmt (Sub);
                  while Present (Elmt) loop
                     Append_Elmt (Rebuild (P, Inner, Node (Elmt)), Names);
                     Next_Elmt (Elmt);
                  end loop;
               else
                  Append_Elmt (P, Names);
               end if;

               return;

            when others =>
               Append_Elmt (P, Names);
               return;
         end case;
      end loop;
   end Collect_Dependent_Names;

   ----------------------------------------
   -- Complete_Optional_Type_Declaration --
   ----------------------------------------

   procedure Complete_Optional_Type_Declaration (T : Entity_Id) is
      Clause : Node_Id;
      Subp   : Entity_Id;
      V      : Entity_Id;

   begin
      Set_Is_Inline_Optional (T);

      --  An equality declared for the partial view, before it was known that
      --  T includes null

      if Has_Private_Declaration (T) or else Present (Incomplete_View (T)) then
         Subp := First_Entity (Scope (T));
         while Present (Subp) loop
            if Ekind (Subp) = E_Function then
               Check_Optional_Equality (Subp);
            end if;

            Next_Entity (Subp);
         end loop;
      end if;

      V := Optional_Value_Type (T);

      --  Any_Type after an error in the type definition

      if V = Any_Type then
         return;
      end if;

      Set_Optional_Wrapper (V, T);

      --  The aspects of T that concern its values. The clauses made for them
      --  are inserted after the declaration of V, before that of T.

      if Present (Aspect_Specifications (Parent (V))) then
         Analyze_Aspect_Specifications (Parent (V), V);

         Clause := Next (Parent (V));
         while Present (Clause) and then Clause /= Parent (T) loop
            Analyze (Clause);
            Next (Clause);
         end loop;
      end if;
   end Complete_Optional_Type_Declaration;

   -------------------------------
   -- Complete_Optional_Wrapper --
   -------------------------------

   procedure Complete_Optional_Wrapper (Full_T : Entity_Id; Inc_T : Entity_Id)
   is
      W : Entity_Id := Optional_Wrapper (Full_T);

      Ignore : Boolean;

   begin
      --  The wrapper of the incomplete view also becomes the wrapper of the
      --  full view (the incomplete view keeps it).

      if No (W) then
         W := Optional_Wrapper (Inc_T);
         Set_Optional_Wrapper (Full_T, W);
      end if;

      --  The error is reported at the first null inclusion of the type, which
      --  is the location of the wrapper.

      Ignore := Check_Wrapped_Type (Full_T, Sloc (W), Inline_OK => False);
   end Complete_Optional_Wrapper;

   ---------------------------
   -- Contains_Inline_Check --
   ---------------------------

   function Contains_Inline_Check (N : Node_Id) return Boolean is
      X : Node_Id := N;
   begin
      loop
         case Nkind (X) is
            when N_Explicit_Dereference =>
               if Is_Inline_Discriminant_Check (Prefix (X)) then
                  return True;
               end if;

               X := Prefix (X);

            when N_Indexed_Component
               | N_Selected_Component
               | N_Slice
            =>
               X := Prefix (X);

            when others =>
               return False;
         end case;
      end loop;
   end Contains_Inline_Check;

   -------------------------
   -- Contains_Unregioned --
   -------------------------

   function Contains_Unregioned (N : Node_Id) return Boolean is
      Found : Boolean := False;

      procedure Scan_List (L : List_Id);
      --  Scan the nodes of L

      function Visit (Nod : Node_Id) return Traverse_Result;
      --  Process one node

      procedure Scan is new Traverse_Proc (Visit);

      ---------------
      -- Scan_List --
      ---------------

      procedure Scan_List (L : List_Id) is
         Nod : Node_Id;
      begin
         if Present (L) then
            Nod := First (L);
            while Present (Nod) and then not Found loop
               Scan (Nod);
               Next (Nod);
            end loop;
         end if;
      end Scan_List;

      -----------
      -- Visit --
      -----------

      function Visit (Nod : Node_Id) return Traverse_Result is
      begin
         if Found then
            return Abandon;
         end if;

         case Nkind (Nod) is
            when N_Explicit_Dereference =>
               Found := Deref_States.Get (Nod).State = Unregioned;

            --  Actions held in semantic fields, which are not traversed

            when N_And_Then
               | N_Or_Else
            =>
               Scan_List (Actions (Nod));

            when N_If_Expression =>
               Scan_List (Then_Actions (Nod));
               Scan_List (Else_Actions (Nod));

            when N_Case_Expression_Alternative =>
               Scan_List (Actions (Nod));

            when N_Elsif_Part
               | N_Iteration_Scheme
            =>
               Scan_List (Condition_Actions (Nod));

            when others =>
               null;
         end case;

         if Found then
            return Abandon;
         else
            return OK;
         end if;
      end Visit;

   --  Start of processing for Contains_Unregioned

   begin
      Scan (N);
      return Found;
   end Contains_Unregioned;

   --------------------------------
   -- Convert_Qualified_Optional --
   --------------------------------

   procedure Convert_Qualified_Optional (N : Node_Id; Typ : Entity_Id) is
      Source : constant Boolean := Comes_From_Source (N);
      Strict : constant Boolean :=
        Nkind (Parent (N)) = N_Qualified_Expression
          and then Comes_From_Source (Parent (N));

   begin
      if Inside_A_Generic
        or else not Is_Optional_Wrapper (Etype (N))
        or else Base_Type (Etype (N)) /= Base_Type (Typ)
        or else Etype (N) = Typ
        or else (Optional_Subtype_Within (Etype (N), Typ)
                  and then not Has_Predicates (Etype (N)))
      then
         return;
      end if;

      Rewrite (N,
        Make_Type_Conversion (Sloc (N),
          Subtype_Mark =>
            New_Occurrence_Of
              ((if Strict then Base_Type (Typ) else Typ), Sloc (N)),
          Expression   => Relocate_Node (N)));

      --  The predicate of Typ is only checked for a conversion from source,
      --  whereas an assignment relies on that check.

      Set_Comes_From_Source (N, Source);
      Analyze (N);
   end Convert_Qualified_Optional;

   ----------------------------------
   -- Detach_Instance_Declarations --
   ----------------------------------

   procedure Detach_Instance_Declarations (Body_Cunit : Node_Id) is
   begin
      if Null_Inclusions_Used then
         Set_Declarations (Aux_Decls_Node (Body_Cunit), No_List);
      end if;
   end Detach_Instance_Declarations;

   -------------------------------------
   -- Convert_Scalar_Optional_Operand --
   -------------------------------------

   procedure Convert_Scalar_Optional_Operand (N : Node_Id) is
      Expr : constant Node_Id    := Expression (N);
      Typ  : constant Entity_Id  := Etype (N);
      From : constant Entity_Id  := Etype (Expr);
      Loc  : constant Source_Ptr := Sloc (Expr);
      Conv : Node_Id;
      S    : Entity_Id;

   begin
      if No (From) or else From = Any_Type then
         return;

      --  T2 (X)  ==>  T2 (X._v)

      elsif Is_Scalar_Type (Typ) then
         if Is_Inline_Optional (From)
           and then Is_Convertible_Value (Typ, Optional_Value_Type (From))
         then
            Check_Out_Formal_Value (N, Expr, Typ);
            Conv := Make_Inline_Value (Expr);
            Set_Expression (N, Conv);
            Analyze (Conv);

            --  The value of null or S is of subtype S, whereas component _v
            --  is of the first subtype. For an actual of mode out or in out,
            --  this is also the subtype that the value takes after the call.

            if Present (Optional_Scalar_Subtype (From))
              and then (Is_Actual_Out_Or_In_Out_Parameter (N)
                         or else not Is_Part_Of_Out_Formal (Expr))
            then
               Set_Etype (Conv, Optional_Scalar_Subtype (From));
            end if;
         end if;

      --  <null or S2> (X)  ==>  <null or S2> (S2 (X))

      elsif Is_Inline_Optional (Typ) and then Is_Scalar_Type (From) then
         S := Optional_Value_Subtype (Typ);

         --  Nothing to do if X is already S2 (Y), in particular if N is the
         --  copy of a default expression that has been resolved.

         if Nkind (Expr) in N_Qualified_Expression | N_Type_Conversion
           and then Is_Entity_Name (Subtype_Mark (Expr))
           and then Entity (Subtype_Mark (Expr)) = S
         then
            return;
         end if;

         if not Is_Fixed_Point_Type (From) then
            Resolve (Expr);
         end if;

         --  <null or S2> (-1) is not a static expression: a value outside of
         --  S2 is not an error, but raises Constraint_Error. This is what a
         --  conversion that does not come from the source does (see Sem_Eval.
         --  Out_Of_Range), but it does not check the predicate of S2.

         if Is_OK_Static_Expression (Expr) then
            Conv :=
              Make_Type_Conversion (Loc,
                Subtype_Mark =>
                  New_Occurrence_Of
                    ((if Has_Predicates (S) then Base_Type (S) else S), Loc),
                Expression   => Expr);

            if Has_Predicates (S) then
               Conv :=
                 Make_Qualified_Expression (Loc,
                   Subtype_Mark => New_Occurrence_Of (S, Loc),
                   Expression   => Conv);
            end if;

         --  It counts as a conversion from the source if N does, so that the
         --  predicate of S2 is checked.

         else
            Conv :=
              Make_Type_Conversion (Loc,
                Subtype_Mark => New_Occurrence_Of (S, Loc),
                Expression   => Expr);
            Preserve_Comes_From_Source (Conv, N);
         end if;

         Set_Expression (N, Conv);
         Analyze (Conv);
      end if;
   end Convert_Scalar_Optional_Operand;

   ------------------------------
   -- Convert_To_Full_Optional --
   ------------------------------

   procedure Convert_To_Full_Optional (N : Node_Id) is
      Full : constant Entity_Id := Implementation_Base_Type (Etype (N));

   begin
      if Is_Private_Type (Etype (N)) and then Is_Inline_Optional (Full) then
         Rewrite (N, Unchecked_Convert_To (Full, Relocate_Node (N)));
         Analyze (N);
      end if;
   end Convert_To_Full_Optional;

   ---------------------------------
   -- Declare_Constrained_Subtype --
   ---------------------------------

   function Declare_Constrained_Subtype
     (Ind     : Node_Id;
      Context : Node_Id) return Entity_Id
   is
      Loc    : constant Source_Ptr := Sloc (Ind);
      Errors : constant Nat        := Serious_Errors_Detected;
      S      : Entity_Id;

   begin
      --  Generate:
      --    subtype XNIS is <Ind>;

      --  The names of the constraint are analyzed there, and not copied: in a
      --  template, they are the ones whose entities are saved.

      S := Declare_Internal_Subtype (Relocate_Node (Ind), Context, "NIS");

      if Serious_Errors_Detected > Errors then
         return Empty;

      elsif Is_Scalar_Type (S) and then not Within_First_Subtype (S) then
         Error_Msg
           ("null inclusion is not supported for a subtype that may have "
            & "values outside of its first subtype", Loc);
         return Empty;
      end if;

      return S;
   end Declare_Constrained_Subtype;

   ------------------------------
   -- Declare_Internal_Subtype --
   ------------------------------

   function Declare_Internal_Subtype
     (Ind     : Node_Id;
      Context : Node_Id;
      Suffix  : String) return Entity_Id
   is
      Decl   : constant Node_Id   := Insertion_Point (Context);
      Scop   : constant Entity_Id := Wrapper_Scope (Decl);
      Pushed : constant Boolean   := Scop /= Current_Scope;
      Index  : Nat                := 0;
      Nam    : Name_Id;
      S      : Entity_Id;
      S_Decl : Node_Id;

   begin
      if Pushed then
         Push_Scope (Scop);
      end if;

      --  The name depends only on the source, as the bounds of a subtype
      --  declared in a package spec may be external symbols.

      loop
         Nam := New_External_Name
                  (Chars (Defining_Entity (Decl)), Suffix, Index);
         exit when No (Current_Entity_In_Scope (Nam));
         Index := Index + 1;
      end loop;

      S := Make_Defining_Identifier (Sloc (Ind), Nam);
      S_Decl :=
        Make_Subtype_Declaration (Sloc (Ind),
          Defining_Identifier => S,
          Subtype_Indication  => Ind);

      --  Its predicate check must be that of a subtype declared in the source:
      --  see the use of Comes_From_Source in Analyze_Subtype_Declaration.

      Set_Comes_From_Source (S_Decl, True);
      Insert_Before (Decl, S_Decl);
      Analyze (S_Decl);
      Set_Is_Internal (S);

      if Pushed then
         Pop_Scope;
      end if;

      return S;
   end Declare_Internal_Subtype;

   ---------------------------------------
   -- Convert_Inherited_Optional_Actual --
   ---------------------------------------

   procedure Convert_Inherited_Optional_Actual
     (Actual : Node_Id;
      Formal : Entity_Id)
   is
      Act_Typ : constant Entity_Id := Etype (Actual);
      Typ     : constant Entity_Id := Etype (Formal);
      Ref     : Node_Id;

   begin
      --  Null has no value to convert or check

      if Ekind (Formal) = E_In_Parameter and then Is_Null_Actual (Actual) then
         Rewrite (Actual, Make_Null (Sloc (Actual)));
         Analyze_And_Resolve (Actual, Base_Type (Typ));
         return;
      end if;

      if Is_Inline_Optional (Typ) and then Is_Volatile_Optional (Actual) then
         Capture_Optional_Operand (Actual);
      end if;

      --  A default expression has been converted from the type of the parent

      if Nkind (Actual) = N_Unchecked_Type_Conversion
        and then Base_Type (Etype (Expression (Actual))) = Base_Type (Typ)
      then
         Rewrite (Actual, Relocate_Node (Expression (Actual)));
      else
         Rewrite (Actual,
           Unchecked_Convert_To (Base_Type (Typ), Relocate_Node (Actual)));
      end if;

      Analyze_And_Resolve (Actual, Base_Type (Typ));

      if Ekind (Formal) = E_In_Parameter
        and then not Is_Empty_List
                       (Make_Inherited_Actual_Checks (Actual, Typ, Act_Typ))
      then
         Ref := Duplicate_Subexpr (Actual);
         Insert_Actions
           (Actual, Make_Inherited_Actual_Checks (Ref, Typ, Act_Typ));
      end if;
   end Convert_Inherited_Optional_Actual;

   ------------------------------
   -- Declaration_Pin_Cleanups --
   ------------------------------

   function Declaration_Pin_Cleanups (Scop : Entity_Id) return List_Id is
      Elmt   : Elmt_Id;
      G_Elmt : Elmt_Id;
      Next_E : Elmt_Id;
      Next_G : Elmt_Id;
      Next_S : Elmt_Id;
      Result : List_Id := No_List;
      S_Elmt : Elmt_Id;
      Target : Entity_Id;
      Unpins : List_Id;

   begin
      if No (Declaration_Slots) then
         return No_List;
      end if;

      Elmt   := First_Elmt (Declaration_Slots);
      S_Elmt := First_Elmt (Declaration_Scopes);
      G_Elmt := First_Elmt (Declaration_Guards);
      while Present (Elmt) loop
         Next_E := Next_Elmt (Elmt);
         Next_S := Next_Elmt (S_Elmt);
         Next_G := Next_Elmt (G_Elmt);

         Target := Node (S_Elmt);

         if No (Target) then
            Target := Scope (Node (Elmt));
         end if;

         if Target = Scop then
            if No (Result) then
               Result := New_List;
            end if;

            Unpins :=
              Make_Unpin_Statements
                (Node (Elmt), Base_Type (Etype (Node (Elmt))));

            --  Generate, for a slot that is not elaborated first:
            --    if Guard then
            --       <unpin Slot>
            --    end if;

            if Present (Node (G_Elmt)) then
               Unpins := New_List (
                 Make_If_Statement (Sloc (Node (Elmt)),
                   Condition       =>
                     New_Occurrence_Of (Node (G_Elmt), Sloc (Node (Elmt))),
                   Then_Statements => Unpins));
            end if;

            Append_List_To (Result, Unpins);
            Remove_Elmt (Declaration_Slots, Elmt);
            Remove_Elmt (Declaration_Scopes, S_Elmt);
            Remove_Elmt (Declaration_Guards, G_Elmt);
         end if;

         Elmt   := Next_E;
         S_Elmt := Next_S;
         G_Elmt := Next_G;
      end loop;

      return Result;
   end Declaration_Pin_Cleanups;

   ---------------------------------
   -- Declare_Invariant_Procedure --
   ---------------------------------

   procedure Declare_Invariant_Procedure (T : Entity_Id) is
      U : constant Entity_Id := Underlying_Type (T);

   begin
      if No (Invariant_Procedure (T)) then

         --  The declaration goes after that of T, whatever the scope that is
         --  being analyzed, and is recorded on all the views of T.

         Push_Scope (Scope (T));
         Build_Invariant_Procedure_Declaration
           (if Present (U) then Base_Type (U) else T);
         Pop_Scope;
      end if;
   end Declare_Invariant_Procedure;

   --------------------------
   -- Establish_Pin_Region --
   --------------------------

   procedure Establish_Pin_Region (N : Node_Id) is
      function Is_Region_Construct (Nod : Node_Id) return Boolean;
      --  True if Nod is a statement, a declaration or a pragma of a list, or
      --  the condition of an if, elsif, exit or while statement

      function In_Unsupported_Context (Nod : Node_Id) return Boolean;
      --  True if Nod is in a construct for which no region is supported
      --  (no transient scope can be established there, or wrapping the
      --  construct would break it): the constraint of a component, the
      --  family of an entry, the entry index of an accept statement or of
      --  an entry body, the triggering statement of an asynchronous select,
      --  the task name of an abort statement, the entry name of a requeue
      --  statement. The dereferences there are judged by the verifier (see
      --  Verify_Pins): accepted if no call that may execute user code can
      --  use their references, rejected otherwise.

      ----------------------------
      -- In_Unsupported_Context --
      ----------------------------

      function In_Unsupported_Context (Nod : Node_Id) return Boolean is
         P : Node_Id := Nod;
      begin
         while Present (P) loop
            case Nkind (P) is
               when N_Abort_Statement
                  | N_Component_Declaration
                  | N_Entry_Body_Formal_Part
                  | N_Entry_Declaration
                  | N_Entry_Index_Specification
                  | N_Requeue_Statement
               =>
                  return True;

               when N_Accept_Statement =>
                  return Present (Entry_Index (P))
                    and then Is_Ancestor_Node (Entry_Index (P), Nod);

               when N_Triggering_Alternative =>
                  return Is_Ancestor_Node (Triggering_Statement (P), Nod);

               when N_Block_Statement
                  | N_Entry_Body
                  | N_Handled_Sequence_Of_Statements
                  | N_Package_Body
                  | N_Package_Specification
                  | N_Protected_Body
                  | N_Subprogram_Body
                  | N_Task_Body
               =>
                  return False;

               when others =>
                  null;
            end case;

            P := Parent (P);
         end loop;

         return False;
      end In_Unsupported_Context;

      -------------------------
      -- Is_Region_Construct --
      -------------------------

      function Is_Region_Construct (Nod : Node_Id) return Boolean is
         Par : constant Node_Id := Parent (Nod);
      begin
         if Is_List_Member (Nod) then
            return Nkind (Nod) in N_Declaration
                                | N_Object_Renaming_Declaration
                                | N_Pragma
                                | N_Procedure_Call_Statement
                                | N_Statement_Other_Than_Procedure_Call;
         else
            return Present (Par)
              and then Nkind (Par) in N_Elsif_Part
                                    | N_Exit_Statement
                                    | N_If_Statement
                                    | N_Iteration_Scheme
              and then Nod = Condition (Par);
         end if;
      end Is_Region_Construct;

      --  Local variables

      Ctx  : Node_Id := N;
      P    : Node_Id := N;
      Scop : Entity_Id;
      S_Nd : Node_Id;

   --  Start of processing for Establish_Pin_Region

   begin
      --  An expression with actions (a declare expression) whose actions or
      --  expression have dereferences for which no region could be
      --  established when they were expanded, because the scope of the
      --  declare expression was open (see below): the region of the
      --  construct that contains it is established now, after the scope has
      --  been closed.

      if Nkind (N) = N_Expression_With_Actions then
         if not Pins_Enabled
           or else In_Spec_Expression
           or else Inside_A_Generic
           or else Unregioned_Count = 0
           or else not Contains_Unregioned (N)
         then
            return;
         end if;

      elsif In_Spec_Expression
        or else Inside_A_Generic
        or else not Is_Pinnable_Dereference (N)
      then
         return;

      elsif not Pins_Enabled then
         if Expander_Active and then Interference_Checks_Suppressed (Empty)
         then
            Set_Deref_State (N, Suppressed);
         end if;

         return;
      end if;

      --  The region of a dereference in a declaration of a declare expression
      --  (or of the actions of another expression with actions) is the
      --  construct that contains the outermost such expression, so that the
      --  objects that hold the pins are declared where they can be cleaned
      --  up. A statement in the actions (the loop of an expanded quantified
      --  expression) is a region of its own.

      while Present (Parent (P)) loop
         P := Parent (P);

         exit when Nkind (P) in N_Block_Statement
                              | N_Compilation_Unit
                              | N_Entry_Body
                              | N_Handled_Sequence_Of_Statements
                              | N_Package_Body
                              | N_Package_Specification
                              | N_Procedure_Call_Statement
                              | N_Protected_Body
                              | N_Statement_Other_Than_Procedure_Call
                              | N_Subprogram_Body
                              | N_Task_Body;

         if Nkind (P) = N_Expression_With_Actions then
            Ctx := P;
         end if;
      end loop;

      if In_Unsupported_Context (Ctx) then
         if Nkind (N) = N_Explicit_Dereference then
            Set_Deref_State (N, Unregioned);

            --  The family of an entry of a protected type: the access check
            --  made for the dereference would be inserted in a place that
            --  the expansion of protected types does not support

            declare
               P : Node_Id := N;
            begin
               while Present (P)
                 and then Nkind (P) not in N_Entry_Body_Formal_Part
                                         | N_Entry_Declaration
                                         | N_Entry_Index_Specification
               loop
                  P := Parent (P);
               end loop;

               if Present (P) and then Comes_From_Source (P) then
                  while Present (P)
                    and then Nkind (P) not in N_Protected_Body
                                            | N_Protected_Definition
                                            | N_Task_Definition
                                            | N_Task_Body
                  loop
                     P := Parent (P);
                  end loop;

                  if Present (P)
                    and then Nkind (P) in N_Protected_Body
                                        | N_Protected_Definition
                  then
                     Error_Msg_N
                       ("optional object in the family of an entry of a "
                        & "protected type is not yet supported", N);
                  end if;
               end if;
            end;
         end if;

         return;
      end if;

      --  The transient scope is pushed on the scope stack: this is possible
      --  only if the innermost open scope encloses the construct to wrap, not
      --  when a scope internal to it is open (the loop of an iterated
      --  component association, for example).

      --  The construct of a block or loop scope is found from the region
      --  construct upwards, as the block or loop statement whose identifier
      --  denotes the scope. (The parent of the entity of a loop is not the
      --  loop statement: every loop, named or not, has an implicit label
      --  declaration in the enclosing declarative part, and a loop or block
      --  may have been rewritten since its entity was created.)

      Scop := Current_Scope;

      if Ekind (Scop) in E_Block | E_Loop
        and then not Scope_Is_Transient
      then
         P := Ctx;
         while Present (P) and then not Is_Region_Construct (P) loop
            P := Parent (P);
         end loop;

         S_Nd := Empty;

         while Present (P) loop
            if Nkind (P) in N_Block_Statement | N_Loop_Statement
              and then Present (Identifier (P))
              and then Is_Entity_Name (Identifier (P))
              and then Entity (Identifier (P)) = Scop
            then
               S_Nd := P;
               exit;

            --  The scope of the choice parameter of an exception handler
            --  (see Sem_Ch11.Analyze_Exception_Handlers), which encloses
            --  the statements of the handler

            elsif Nkind (P) = N_Exception_Handler
              and then Present (Choice_Parameter (P))
              and then Scope (Choice_Parameter (P)) = Scop
            then
               S_Nd := P;
               exit;
            end if;

            P := Parent (P);
         end loop;

         --  The construct of the scope must enclose the statement or
         --  declaration (or condition) that contains Ctx. Otherwise a scope
         --  internal to the construct is open (the loop of an iterated
         --  component association or of a quantified expression being
         --  analyzed, or the scope of a declare expression): the region is
         --  then established when the construct is expanded (the
         --  dereference is analyzed again in the code built for it, or see
         --  Expand_N_Expression_With_Actions and Establish_Deferred_Pin_
         --  Region). The dereference is marked so that this is done (and,
         --  if not, so that the verifier judges it).

         if No (S_Nd) then
            if Nkind (N) = N_Explicit_Dereference then
               Set_Deref_State (N, Unregioned);
            end if;

            return;
         end if;
      end if;

      Establish_Transient_Scope (Ctx, Manage_Sec_Stack => False);

      --  No transient scope is open if Exp_Ch7.Find_Transient_Context has
      --  found no construct to wrap (the range of a loop parameter
      --  specification, a component or entry family constraint, an index
      --  of an abort, requeue or accept statement...): the bound or index
      --  may still be captured in a declaration whose region is established
      --  when it is expanded (see Establish_Deferred_Pin_Region); otherwise
      --  the verifier judges the dereference.

      if Nkind (N) = N_Explicit_Dereference
        and then not Transient_Scope_Open
      then
         Set_Deref_State (N, Unregioned);
      end if;
   end Establish_Pin_Region;

   -----------------------------------
   -- Establish_Deferred_Pin_Region --
   -----------------------------------

   procedure Establish_Deferred_Pin_Region (N : Node_Id) is
   begin
      --  The constructs for which Exp_Ch7.Find_Transient_Context returns
      --  the construct itself (so that it is wrapped at the end of its own
      --  expansion, see Expander.Expand), when they contain dereferences
      --  for which no region could be established when they were expanded:
      --  typically the declaration of a constant made to capture a bound or
      --  an index (by Remove_Side_Effects) before the construct that uses
      --  it, which is analyzed after the expression it relocates.

      if Unregioned_Count = 0
        or else Nkind (N) not in N_Assignment_Statement
                               | N_Object_Declaration
                               | N_Procedure_Call_Statement
        or else not Pins_Enabled
        or else In_Spec_Expression
        or else Inside_A_Generic
        or else Transient_Scope_Open
        or else not Contains_Unregioned (N)
      then
         return;
      end if;

      --  A call that is the alternative of a conditional or timed entry
      --  call is wrapped with that construct (see Find_Transient_Context):
      --  its region is established by its dereferences, or judged by the
      --  verifier.

      if Nkind (N) = N_Procedure_Call_Statement
        and then Nkind (Parent (N)) = N_Entry_Call_Alternative
      then
         return;
      end if;

      --  Only a statement or declaration of a sequence of statements or of
      --  a declarative list: not an action of an expression (a declaration
      --  of a declare expression), whose region is the construct that
      --  contains the expression (see Establish_Pin_Region).

      if not Is_List_Member (N)
        or else Nkind (Parent (N)) in N_Case_Expression_Alternative
                                    | N_Subexpr
        or else (Nkind (Parent (N)) in N_Elsif_Part | N_Iteration_Scheme
                  and then List_Containing (N) =
                             Condition_Actions (Parent (N)))
      then
         return;
      end if;

      Establish_Transient_Scope (N, Manage_Sec_Stack => False);
   end Establish_Deferred_Pin_Region;

   ----------------------
   -- Evaluated_Before --
   ----------------------

   function Evaluated_Before (A, B : Node_Id) return Boolean is
      Anc : constant Elist_Id := New_Elmt_List;
      Ca  : Node_Id;
      Cb  : Node_Id := Empty;
      P   : Node_Id;
      X   : Node_Id;

      function In_List (N : Node_Id; L : List_Id) return Boolean is
        (Present (L)
          and then Is_List_Member (N)
          and then List_Containing (N) = L);
      --  True if N is a member of L

      function Sequential (N : Node_Id) return Boolean;
      --  True if N is a member of a list whose members are evaluated in
      --  order (statements, declarations, actions)

      ----------------
      -- Sequential --
      ----------------

      function Sequential (N : Node_Id) return Boolean is
      begin
         if Nkind (N) in N_Subexpr then
            return Nkind (N) in N_Procedure_Call_Statement
                              | N_Raise_xxx_Error;
         end if;

         return Nkind (N) not in N_Case_Expression_Alternative
                               | N_Component_Association
                               | N_Discriminant_Association
                               | N_Iterated_Component_Association
                               | N_Iterated_Element_Association
                               | N_Parameter_Association
                               | N_Pragma_Argument_Association
                               | N_Subtype_Indication;
      end Sequential;

   --  Start of processing for Evaluated_Before

   begin
      if No (A) or else No (B) or else A = B then
         return False;
      end if;

      --  The ancestors of A, A included

      X := A;
      while Present (X) loop
         Append_Elmt (X, Anc);
         X := Parent (X);
      end loop;

      --  The innermost common ancestor P and its child Cb towards B

      X := B;
      while Present (X) and then not Contains (Anc, X) loop
         Cb := X;
         X  := Parent (X);
      end loop;

      if No (X) then
         return False;
      end if;

      P := X;

      --  B contains A: the user code of B runs after A if B is a call
      --  (its actuals are evaluated before it). A contains B.

      if P = B then
         return Nkind (B) in N_Entry_Call_Statement
                           | N_Function_Call
                           | N_Op
                           | N_Procedure_Call_Statement;
      elsif P = A then
         return False;
      end if;

      Ca := A;
      while Parent (Ca) /= P loop
         Ca := Parent (Ca);
      end loop;

      --  The alternatives of a case expression or statement are
      --  mutually exclusive

      if Nkind (P) in N_Case_Expression | N_Case_Statement
        and then Ca /= Expression (P)
        and then Cb /= Expression (P)
      then
         return True;
      end if;

      --  Members of a same list

      if Is_List_Member (Ca)
        and then Is_List_Member (Cb)
        and then List_Containing (Ca) = List_Containing (Cb)
      then
         --  The condition of an if expression first, then one of the
         --  dependent expressions

         if Nkind (P) = N_If_Expression then
            return Cb /= First (Expressions (P));

         elsif Sequential (Ca) then
            X := Next (Ca);
            while Present (X) loop
               if X = Cb then
                  return True;
               end if;

               Next (X);
            end loop;
         end if;

         return False;
      end if;

      case Nkind (P) is
         when N_And_Then
            | N_Or_Else
         =>
            return (Ca = Left_Opnd (P) and then Cb /= Left_Opnd (P))
              or else (In_List (Ca, Actions (P))
                        and then Cb = Right_Opnd (P));

         when N_If_Expression =>
            declare
               Cond : constant Node_Id := First (Expressions (P));

               function Part (C : Node_Id) return Natural is
                 (if C = Cond then 0
                  elsif C = Next (Cond)
                    or else In_List (C, Then_Actions (P))
                  then 1
                  else 2);
               --  0 for the condition, 1 for the then part, 2 for the
               --  else part

               function Is_Action (C : Node_Id) return Boolean is
                 (In_List (C, Then_Actions (P))
                   or else In_List (C, Else_Actions (P)));
               --  True if C is an action of a dependent expression

            begin
               return (Part (Ca) = 0 and then Part (Cb) /= 0)
                 or else (Part (Ca) /= 0
                           and then Part (Cb) /= 0
                           and then Part (Ca) /= Part (Cb))
                 or else (Part (Ca) = Part (Cb)
                           and then Part (Ca) /= 0
                           and then Is_Action (Ca)
                           and then not Is_Action (Cb));
            end;

         when N_Case_Expression
            | N_Case_Statement
         =>
            return Ca = Expression (P);

         when N_Case_Expression_Alternative
            | N_Expression_With_Actions
         =>
            return In_List (Ca, Actions (P)) and then Cb = Expression (P);

         when N_If_Statement =>
            if Ca = Condition (P) then
               return True;
            elsif Cb = Condition (P) then
               return False;
            elsif In_List (Ca, Else_Statements (P)) then
               return In_List (Cb, Then_Statements (P));
            else
               return True;
            end if;

         when N_Elsif_Part =>
            return (In_List (Ca, Condition_Actions (P))
                     and then (Cb = Condition (P)
                                or else
                                  In_List (Cb, Then_Statements (P))))
              or else (Ca = Condition (P)
                        and then In_List (Cb, Then_Statements (P)));

         --  Within one iteration: the scheme, then the statements (see
         --  Loop_Between for the next iterations)

         when N_Loop_Statement =>
            return Ca = Iteration_Scheme (P)
              and then In_List (Cb, Statements (P));

         when N_Iteration_Scheme =>
            return In_List (Ca, Condition_Actions (P))
              and then Cb = Condition (P);

         when N_Block_Statement
            | N_Entry_Body
            | N_Package_Body
            | N_Subprogram_Body
            | N_Task_Body
         =>
            return In_List (Ca, Declarations (P))
              and then Cb = Handled_Statement_Sequence (P);

         when N_Extended_Return_Statement =>
            return In_List (Ca, Return_Object_Declarations (P))
              and then Cb = Handled_Statement_Sequence (P);

         when N_Handled_Sequence_Of_Statements =>
            return In_List (Ca, Statements (P))
              and then In_List (Cb, Exception_Handlers (P));

         --  The operands of an operator, the actuals of a call, the name
         --  and the expression of an assignment, the prefix and the
         --  indexes of a component... are evaluated in an arbitrary order

         when others =>
            return False;
      end case;
   end Evaluated_Before;

   ---------------------------
   -- Hoist_Allocator_Calls --
   ---------------------------

   procedure Hoist_Allocator_Calls (N : Node_Id) is

      function Has_Call (E : Node_Id) return Boolean;
      --  True if E contains a function call (other than in an expression
      --  with actions, whose actions would be moved too)

      function Has_Any_Call (E : Node_Id) return Boolean;
      --  True if E contains a function call anywhere

      function Has_Optional_Deref (E : Node_Id) return Boolean;
      --  True if E contains the dereference of the value of an optional
      --  object (whose access check may fail)

      procedure Hoist_In (Agg : Node_Id; Names : Boolean);
      --  Process the components of aggregate Agg: those that call a
      --  function, or if Names, those that dereference optional objects

      --------------
      -- Has_Call --
      --------------

      function Has_Call (E : Node_Id) return Boolean is
         Found : Boolean := False;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for a function call

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Nkind (Nod) = N_Function_Call then
               Found := True;
               return Abandon;
            elsif Nkind (Nod) in N_Expression_With_Actions
                               | N_If_Expression
                               | N_Case_Expression
                               | N_Quantified_Expression
                               | N_Short_Circuit
                               | N_Iterated_Component_Association
                               | N_Iterated_Element_Association
            then
               --  (conditional or repeated evaluation, or actions: not
               --  hoisted)

               Found := False;
               return Abandon;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

      begin
         Search (E);
         return Found;
      end Has_Call;

      ------------------
      -- Has_Any_Call --
      ------------------

      function Has_Any_Call (E : Node_Id) return Boolean is
         Found : Boolean := False;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for a function call

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Nkind (Nod) = N_Function_Call then
               Found := True;
               return Abandon;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

      begin
         Search (E);
         return Found;
      end Has_Any_Call;

      ------------------------
      -- Has_Optional_Deref --
      ------------------------

      function Has_Optional_Deref (E : Node_Id) return Boolean is
         Found : Boolean := False;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for an optional dereference

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Is_Optional_Dereference (Nod) then
               Found := True;
               return Abandon;
            elsif Nkind (Nod) in N_Expression_With_Actions
                               | N_If_Expression
                               | N_Case_Expression
                               | N_Quantified_Expression
                               | N_Short_Circuit
            then
               Found := False;
               return Abandon;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

      begin
         Search (E);
         return Found;
      end Has_Optional_Deref;

      --------------
      -- Hoist_In --
      --------------

      procedure Hoist_In (Agg : Node_Id; Names : Boolean) is
         procedure Hoist (E : Node_Id);
         --  Process component expression E

         -----------
         -- Hoist --
         -----------

         procedure Hoist (E : Node_Id) is
            X : Node_Id := E;
         begin
            if Nkind (X) = N_Qualified_Expression then
               X := Expression (X);
            end if;

            if Nkind (X) in N_Aggregate | N_Extension_Aggregate then
               Hoist_In (X, Names);

            elsif not Names
              and then Present (Etype (E))
              and then Is_Elementary_Type (Etype (E))
              and then not Is_Static_Expression (E)
              and then Has_Call (E)
            then
               Remove_Side_Effects (E);

            --  (a renaming of the result of the call; not for a result that
            --  needs finalization: it would be copied into the block, with
            --  an adjustment, instead of being moved there)

            elsif not Names
              and then Nkind (E) = N_Function_Call
              and then Present (Etype (E))
              and then not Needs_Finalization (Etype (E))
            then
               Remove_Side_Effects (E, Name_Req => True);

            --  (after the calls: no call comes between the evaluation of the
            --  name and the copy of its value into the block)

            elsif Names
              and then Present (Etype (E))
              and then Is_Object_Reference (E)
              and then Has_Optional_Deref (E)
            then
               Remove_Side_Effects
                 (E, Name_Req => True, Variable_Ref => True);
            end if;
         end Hoist;

         Assoc  : Node_Id;
         Choice : Node_Id;
         Expr   : Node_Id;

      begin
         if Present (Expressions (Agg)) then
            Expr := First (Expressions (Agg));
            while Present (Expr) loop
               Hoist (Expr);
               Next (Expr);
            end loop;
         end if;

         if Present (Component_Associations (Agg)) then
            Assoc := First (Component_Associations (Agg));
            while Present (Assoc) loop

               --  (not an expression for several components, which is
               --  evaluated for each of them)

               if Nkind (Assoc) = N_Component_Association
                 and then not Box_Present (Assoc)
                 and then Present (Expression (Assoc))
                 and then List_Length (Choices (Assoc)) = 1
               then
                  Choice := First (Choices (Assoc));

                  if Nkind (Choice) not in N_Others_Choice | N_Range
                    and then not (Is_Entity_Name (Choice)
                                   and then Present (Entity (Choice))
                                   and then Is_Type (Entity (Choice)))
                  then
                     Hoist (Expression (Assoc));
                  end if;
               end if;

               Next (Assoc);
            end loop;
         end if;
      end Hoist_In;

      Expr : Node_Id;

   --  Start of processing for Hoist_Allocator_Calls

   begin
      if Nkind (N) /= N_Allocator
        or else No (Etype (N))
        or else not Is_Access_Type (Etype (N))
        or else not Is_Optional_Wrapper_Access (Base_Type (Etype (N)))
        or else Nkind (Expression (N)) /= N_Qualified_Expression
        or else not Expander_Active
      then
         return;
      end if;

      Expr := Expression (Expression (N));

      while Nkind (Expr) = N_Qualified_Expression loop
         Expr := Expression (Expr);
      end loop;

      --  (the names only if no call is left in the aggregate: the reference
      --  that the name yields must not live across a call)

      if Nkind (Expr) = N_Aggregate then
         Hoist_In (Expr, Names => False);

         if not Has_Any_Call (Expr) then
            Hoist_In (Expr, Names => True);
         end if;
      end if;
   end Hoist_Allocator_Calls;

   ------------------------------------
   -- Expand_Optional_Image_Or_Value --
   ------------------------------------

   procedure Expand_Optional_Image_Or_Value (N : Node_Id) is
      Loc  : constant Source_Ptr := Sloc (N);
      Typ  : constant Entity_Id  := Etype (N);
      V    : constant Entity_Id  :=
        Optional_Value_Type (Entity (Prefix (N)));
      Expr : constant Node_Id    := First (Expressions (N));

      function Make_Value_Attribute (Arg : Node_Id) return Node_Id is
        (Make_Attribute_Reference (Loc,
           Prefix         => New_Occurrence_Of (V, Loc),
           Attribute_Name => Attribute_Name (N),
           Expressions    => New_List (Arg)));
      --  Return V'Attr (Arg), Attr being the attribute of N

      Idx : Entity_Id;
      Str : Entity_Id;
      Tmp : Entity_Id;

   begin
      --  Generate:

      --    Tmp : constant T := X;
      --    Str : constant String :=
      --            (if Tmp._h then V'Image (Tmp._v) else "NULL");

      --  and replace N with Str. N cannot be the if expression itself: in an
      --  aggregate, the expansion of a conditional expression of type String
      --  is delayed until that of the aggregate, but the component subtype is
      --  checked before that, once N is resolved. This check would capture the
      --  value of the unexpanded expression, whose actions would be lost (the
      --  branches of a conditional expression from source are checked instead).

      if Attribute_Name (N) /= Name_Value then
         Tmp := Make_Temporary (Loc, 'R', Expr);
         Insert_Action (N,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Tmp,
             Constant_Present    => True,
             Object_Definition   =>
               New_Occurrence_Of (Base_Type (Entity (Prefix (N))), Loc),
             Expression          => Relocate_Node (Expr)));

         Str := Make_Temporary (Loc, 'S');
         Insert_Action (N,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Str,
             Constant_Present    => True,
             Object_Definition   => New_Occurrence_Of (Typ, Loc),
             Expression          =>
               Make_If_Expression (Loc,
                 Expressions => New_List (
                   Make_Inline_Has (New_Occurrence_Of (Tmp, Loc)),
                   Make_Value_Attribute
                     (Make_Inline_Value
                       (New_Occurrence_Of (Tmp, Loc), Checked => False)),
                   Make_String_Literal (Loc, "NULL")))));

         Rewrite (N, New_Occurrence_Of (Str, Loc));

      --  The string is compared with "null" (ignoring the case, and leading
      --  and trailing spaces) as with the image of the only literal of an
      --  enumeration type (see Exp_Imgv.Expand_Valid_Value_Attribute).
      --  Generate:

      --    Idx : constant array (0 .. 1) of Integer_8 := (1, 5);

      --    (if Valid_Value_Enumeration_8
      --          ("NULL", Idx'Address, null, 0, False, Str)
      --     then null
      --     else V'(V'Value (Str)))

      else
         Remove_Side_Effects (Expr);
         Idx := Make_Temporary (Loc, 'I');

         Insert_Action (N,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Idx,
             Constant_Present    => True,
             Object_Definition   =>
               Make_Constrained_Array_Definition (Loc,
                 Discrete_Subtype_Definitions => New_List (
                   Make_Range (Loc,
                     Low_Bound  => Make_Integer_Literal (Loc, 0),
                     High_Bound => Make_Integer_Literal (Loc, 1))),
                 Component_Definition         =>
                   Make_Component_Definition (Loc,
                     Subtype_Indication =>
                       New_Occurrence_Of (Standard_Integer_8, Loc))),
             Expression          =>
               Make_Aggregate (Loc,
                 Expressions => New_List (
                   Make_Integer_Literal (Loc, 1),
                   Make_Integer_Literal (Loc, 5)))));

         Rewrite (N,
           Make_If_Expression (Loc,
             Expressions => New_List (
               Make_Function_Call (Loc,
                 Name                   =>
                   New_Occurrence_Of
                     (RTE (RE_Valid_Value_Enumeration_8), Loc),
                 Parameter_Associations => New_List (
                   Make_String_Literal (Loc, "NULL"),
                   Make_Attribute_Reference (Loc,
                     Prefix         => New_Occurrence_Of (Idx, Loc),
                     Attribute_Name => Name_Address),
                   Make_Null (Loc),
                   Make_Integer_Literal (Loc, 0),
                   New_Occurrence_Of (Standard_False, Loc),
                   New_Copy_Tree (Expr))),
               Make_Null (Loc),
               Make_Qualified_Expression (Loc,
                 Subtype_Mark => New_Occurrence_Of (V, Loc),
                 Expression   =>
                   Make_Value_Attribute (New_Copy_Tree (Expr))))));
      end if;

      Analyze_And_Resolve (N, Typ);
   end Expand_Optional_Image_Or_Value;

   -----------------------------------------
   -- Finalize_Declare_Expression_Objects --
   -----------------------------------------

   procedure Finalize_Declare_Expression_Objects (N : Node_Id) is

      procedure Remove_Finalization_After_Context (M : Entity_Id);
      --  M is the master node of a constant of N. If its declaration is
      --  in the actions of the transient scope of an expression, they
      --  become the declarations of the transient block of the expression,
      --  whose finalizer finalizes the constant: remove the finalization
      --  after the statement that contains N (Process_Transients_In_
      --  Expression), which would run after the block is left, when the
      --  storage of M is gone.

      ---------------------------------------
      -- Remove_Finalization_After_Context --
      ---------------------------------------

      procedure Remove_Finalization_After_Context (M : Entity_Id) is
         Decl  : constant Node_Id := Parent (M);
         Found : Boolean := False;
         P     : Node_Id;
         S     : Node_Id;
      begin
         if Nkind (Decl) /= N_Object_Declaration
           or else not Is_List_Member (Decl)
         then
            return;
         end if;

         --  N in a list of expressions (an actual of a call, for example):
         --  the finalization inserted after its master context, N itself
         --  (Exp_Ch4.Process_Transients_In_Expression), is a statement in
         --  that list, which is not code (a crash in gigi, fuzz seed 530281,
         --  N being an actual of the source of an assignment whose target
         --  is an optional object, captured by a renaming). The constant is
         --  finalized at the end of the actions of N (below), and by the
         --  finalizer of its master if N is not evaluated.

         if Is_List_Member (N)
           and then Nkind (N) in N_Subexpr
           and then Present (Next (N))
           and then Nkind (Next (N)) = N_Procedure_Call_Statement
           and then Is_Entity_Name (Name (Next (N)))
           and then Is_RTE (Entity (Name (Next (N))), RE_Finalize_Object)
           and then Present (Parameter_Associations (Next (N)))
           and then Is_Entity_Name (First (Parameter_Associations (Next (N))))
           and then Entity (First (Parameter_Associations (Next (N)))) = M
         then
            Remove (Next (N));
            return;
         end if;

         for J in reverse 0 .. Scope_Stack.Last loop
            if Scope_Stack.Table (J).Is_Transient
              and then Present (Scope_Stack.Table (J).Node_To_Be_Wrapped)
              and then Nkind (Scope_Stack.Table (J).Node_To_Be_Wrapped)
                         in N_Subexpr
              and then List_Containing (Decl) =
                         Scope_Stack.Table (J).Actions_To_Be_Wrapped (Before)
            then
               Found := True;
               exit;
            end if;
         end loop;

         if not Found then
            return;
         end if;

         P := Parent (N);
         while Present (P) loop
            if Is_List_Member (P) then
               S := Next (P);
               while Present (S) loop
                  if Nkind (S) = N_Procedure_Call_Statement
                    and then Is_Entity_Name (Name (S))
                    and then Is_RTE (Entity (Name (S)), RE_Finalize_Object)
                    and then Present (Parameter_Associations (S))
                    and then Is_Entity_Name
                               (First (Parameter_Associations (S)))
                    and then Entity (First (Parameter_Associations (S))) = M
                  then
                     Remove (S);
                     return;
                  end if;

                  Next (S);
               end loop;
            end if;

            exit when Nkind (P) in N_Statement_Other_Than_Procedure_Call
                                 | N_Procedure_Call_Statement
                                 | N_Declaration;
            P := Parent (P);
         end loop;
      end Remove_Finalization_After_Context;

      Expr  : constant Node_Id := Expression (N);
      Loc   : constant Source_Ptr := Sloc (N);
      Nodes : constant Elist_Id := New_Elmt_List;
      Act   : Node_Id;
      Arg   : Node_Id;
      Elmt  : Elmt_Id;
      Obj   : Entity_Id;
      Tmp   : Entity_Id;

   begin
      if Nkind (N) /= N_Expression_With_Actions
        or else No (Actions (N))
        or else No (Etype (Expr))
        or else not Is_Elementary_Type (Etype (Expr))
        or else Is_Access_Type (Etype (Expr))
        or else Is_Descendant_Of_Address (Etype (Expr))
      then
         return;
      end if;

      --  The master nodes of the constants of N: the attachments of the
      --  constants to their master nodes

      Act := First (Actions (N));
      while Present (Act) loop
         if Nkind (Act) = N_Procedure_Call_Statement
           and then Is_Entity_Name (Name (Act))
           and then Is_RTE (Entity (Name (Act)), RE_Attach_Object_To_Node)
           and then Present (Parameter_Associations (Act))
         then
            Arg := First (Parameter_Associations (Act));

            --  (also the other objects of the actions attached to a master
            --  node: the temporaries of the actuals of a call, of the
            --  components of an aggregate, or the result of a function
            --  captured by reference, Rnn.all, which the evaluation of the
            --  names of optional objects first, see Order_Optional_Actuals
            --  and Hoist_Allocator_Calls, declares there; review 11, fuzz
            --  seeds 4009560 and 4017660)

            if Nkind (Arg) = N_Attribute_Reference
              and then Attribute_Name (Arg) = Name_Address
              and then Present (Next (Arg))
              and then Present (Next (Next (Arg)))
              and then Is_Entity_Name (Next (Next (Arg)))
            then
               Obj := Empty;

               if Is_Entity_Name (Prefix (Arg)) then
                  Obj := Entity (Prefix (Arg));

               elsif Nkind (Prefix (Arg)) = N_Explicit_Dereference
                 and then Is_Entity_Name (Prefix (Prefix (Arg)))
                 and then Ekind (Entity (Prefix (Prefix (Arg)))) = E_Constant
                 and then not Comes_From_Source
                                (Entity (Prefix (Prefix (Arg))))
               then
                  Obj := Entity (Prefix (Prefix (Arg)));
               end if;

               if Present (Obj)
                 and then Ekind (Obj) in E_Constant | E_Variable
                 and then Present (Etype (Obj))
                 and then Is_List_Member (Parent (Obj))
                 and then List_Containing (Parent (Obj)) = Actions (N)
               then
                  Append_Elmt (Entity (Next (Next (Arg))), Nodes);
               end if;
            end if;
         end if;

         Next (Act);
      end loop;

      if Is_Empty_Elmt_List (Nodes) then
         return;
      end if;

      --  The value is computed before the finalization: unless it is a
      --  constant, capture it

      --    Tmp : constant Typ := Expr;

      if not (Is_Entity_Name (Expr)
               and then Present (Entity (Expr))
               and then Ekind (Entity (Expr)) = E_Constant
               and then No (Renamed_Object (Entity (Expr))))
      then
         Tmp := Make_Temporary (Loc, 'R');
         Append_To (Actions (N),
           Make_Object_Declaration (Loc,
             Defining_Identifier => Tmp,
             Constant_Present    => True,
             Object_Definition   =>
               New_Occurrence_Of
                 ((if Is_Itype (Etype (Expr)) then Base_Type (Etype (Expr))
                   else Etype (Expr)), Loc),
             Expression          => Relocate_Node (Expr)));
         Set_Expression (N, New_Occurrence_Of (Tmp, Loc));
         Analyze (Last (Actions (N)));
         Analyze_And_Resolve (Expression (N), Etype (Tmp));
      end if;

      --  Generate at the end of the actions, for each constant:
      --    Finalize_Object (Node, <finalize address>);

      Elmt := First_Elmt (Nodes);
      while Present (Elmt) loop
         Append_To (Actions (N),
           Make_Finalize_Call_For_Node (Loc, Node (Elmt)));
         Analyze (Last (Actions (N)));
         Remove_Finalization_After_Context (Node (Elmt));
         Next_Elmt (Elmt);
      end loop;
   end Finalize_Declare_Expression_Objects;

   ----------------------------
   -- Evaluate_Optional_Name --
   ----------------------------

   procedure Evaluate_Optional_Name (N : Node_Id) is
      Expr : Node_Id;

   begin
      case Nkind (N) is
         when N_Explicit_Dereference =>
            if Is_Optional_Dereference (N) then
               Evaluate_Optional_Name (Prefix (N));
            else
               Force_Evaluation (Prefix (N));
            end if;

         when N_Indexed_Component =>
            Evaluate_Optional_Name (Prefix (N));
            Expr := First (Expressions (N));
            while Present (Expr) loop
               Force_Evaluation (Expr);
               Next (Expr);
            end loop;

         when N_Slice =>
            Evaluate_Optional_Name (Prefix (N));
            Expr := Discrete_Range (N);

            if Nkind (Expr) = N_Subtype_Indication then
               Expr := Range_Expression (Constraint (Expr));
            end if;

            if Nkind (Expr) = N_Range then
               Force_Evaluation (Low_Bound  (Expr));
               Force_Evaluation (High_Bound (Expr));
            end if;

         when N_Selected_Component =>
            Evaluate_Optional_Name (Prefix (N));

         when N_Expression_With_Actions
            | N_Qualified_Expression
            | N_Type_Conversion
            | N_Unchecked_Type_Conversion
         =>
            Evaluate_Optional_Name (Expression (N));

         when others =>
            null;
      end case;
   end Evaluate_Optional_Name;

   ---------------------------
   -- Exclude_Optional_Null --
   ---------------------------

   function Exclude_Optional_Null (Ind : Node_Id) return Boolean is
      Mark   : constant Node_Id :=
        (if Nkind (Ind) = N_Subtype_Indication
         then Subtype_Mark (Ind)
         else Ind);
      Preset : constant Boolean :=
        Is_Entity_Name (Mark) and then Present (Entity (Mark));
      S      : Entity_Id;
      V      : Entity_Id;

   begin
      if Null_Inclusions_Used then
         Find_Type (Mark);

         if Is_Entity_Name (Mark)
           and then Present (Entity (Mark))
           and then Is_Type (Entity (Mark))
         then
            S := Entity (Mark);

            if Is_Optional_Type (S) then
               V := Excluded_Null_Subtype (S);

               if No (V) then
                  Error_Msg_N
                    ("`NOT NULL` is not yet supported for an optional subtype "
                     & "whose type is not scalar", Mark);
                  Rewrite (Ind, New_Occurrence_Of (Any_Type, Sloc (Ind)));
                  return True;

               --  The predicate would be lost. V avoids further errors.

               elsif Has_Predicates (S) then
                  Error_Msg_N
                    ("`NOT NULL` is not yet supported for an optional subtype "
                     & "with a predicate", Mark);

               else
                  Append_New_Elmt (S, Bypassed_Subtypes);
               end if;

               Set_Entity (Mark, V);
               Set_Etype  (Mark, V);
               return True;

            --  The mark already denotes V (it is only analyzed once if it has
            --  been resolved by the call above).

            elsif Preset and then Is_Scalar_Type (S) then
               return True;
            end if;
         end if;
      end if;

      --  The same message as that of the parser without the extensions

      if All_Extensions_Allowed
        and then Is_Scalar_Constraint (Ind)

        --  Not after an error on the subtype mark

        and then not Error_Posted (Mark)
        and then not (Is_Entity_Name (Mark)
                       and then Entity (Mark) = Any_Type)
      then
         Error_Msg
           ("`NOT NULL` not allowed if constraint given",
            Sloc (Constraint (Ind)));
      end if;

      return False;
   end Exclude_Optional_Null;

   procedure Exclude_Optional_Null (Ind : Node_Id) is
      Unused : constant Boolean := Exclude_Optional_Null (Ind);
   begin
      null;
   end Exclude_Optional_Null;

   ---------------------------
   -- Excluded_Null_Subtype --
   ---------------------------

   function Excluded_Null_Subtype (S : Entity_Id) return Entity_Id is
      T : Entity_Id;

   begin
      if Is_Inline_Optional (S) then
         return Optional_Value_Subtype (S);

      --  The optional of a private type is boxed, also if the full view is
      --  scalar, which may be visible here.

      else
         T := Optional_Designated_Type (S);
         return (if Is_Scalar_Type (T) then T else Empty);
      end if;
   end Excluded_Null_Subtype;

   ----------------------
   -- Existing_Wrapper --
   ----------------------

   function Existing_Wrapper (Typ : Entity_Id) return Entity_Id is
      W : Entity_Id := Optional_Wrapper (Typ);

   begin
      if No (W) and then Present (Incomplete_View (Typ)) then
         W := Optional_Wrapper (Incomplete_View (Typ));
      end if;

      if No (W)
        and then Is_Private_Type (Typ)
        and then Present (Full_View (Typ))
      then
         W := Optional_Wrapper (Full_View (Typ));
      end if;

      --  A wrapper declared in a subprogram, block or task body can only be
      --  used while that dynamic scope is active (the wrapper is not used by
      --  name, so its visibility does not matter), i.e. within it. This is
      --  tested on the scopes of the entities rather than on the scope stack,
      --  which does not contain the enclosing scopes of an instance when its
      --  body is analyzed.

      if Present (W)
        and then not Is_Library_Level_Entity (W)
        and then not Scope_Within_Or_Same
                       (Current_Scope, Enclosing_Dynamic_Scope (W))
      then
         return Empty;

      --  A wrapper declared in an ignored Ghost scope is removed with it

      elsif Present (W) and then In_Ignored_Ghost_Scope (W) then
         return Empty;
      end if;

      return W;
   end Existing_Wrapper;

   ----------------------
   -- Defer_Derivation --
   ----------------------

   function Defer_Derivation
     (Parent_Type  : Entity_Id;
      Derived_Type : Entity_Id) return Boolean
   is
      Decl  : constant Node_Id := Parent (Derived_Type);
      Elmt  : Elmt_Id;
      F     : Entity_Id;
      Found : Boolean := False;
      Subp  : Entity_Id;

   begin
      if not Null_Inclusions_Used
        or else No (First_Subtype_Wrapper (Parent_Type))
        or else Is_Tagged_Type (Parent_Type)
        or else Is_Tagged_Type (Derived_Type)
        or else Is_Generic_Type (Derived_Type)
      then
         return False;

      --  The declaration of a type with constraints has been rewritten as a
      --  subtype declaration. That made in an instance for the actual of a
      --  formal type declares no new type.

      elsif not (Nkind (Decl) = N_Full_Type_Declaration
                  or else (Nkind (Decl) = N_Subtype_Declaration
                            and then No (Generic_Parent_Type (Decl))))
      then
         return False;

      --  A type derived from a formal type inherits the subprograms that the
      --  latter has in the generic unit, also in the instances.

      elsif Present (Formal_Ancestor (Derived_Type)) then
         return False;
      end if;

      for J in reverse 1 .. Derivations.Last loop
         if Derivations.Table (J).Derived_Type = Derived_Type then
            return False;
         end if;
      end loop;

      --  Is the wrapper of the parent type used by a primitive?

      Elmt :=
        First_Elmt
          (Collect_Primitive_Operations (Parent_Type, Both_Views => True));
      while Present (Elmt) and then not Found loop
         Subp  := Node (Elmt);
         Found := Is_Optional_Primitive_Of (Parent_Type, Subp, Subp);

         F := First_Formal (Subp);
         while Present (F) and then not Found loop
            Found := Is_Optional_Primitive_Of (Parent_Type, F, Subp);
            Next_Formal (F);
         end loop;

         Next_Elmt (Elmt);
      end loop;

      --  If a wrapper of the derived type would not be legal here, the
      --  subprograms are inherited as if null or Parent were another type.

      if not Found
        or else (not Is_Inline_Candidate (Derived_Type)
                  and then Heap_Restriction /= "")
      then
         return False;
      end if;

      Derivations.Append ((Parent_Type, Derived_Type, Begun => False));
      return True;
   end Defer_Derivation;

   ---------------------------
   -- Derived_Optional_Type --
   ---------------------------

   function Derived_Optional_Type
     (Typ          : Entity_Id;
      Parent_Type  : Entity_Id;
      Derived_Type : Entity_Id) return Entity_Id
   is
   begin
      if Null_Inclusions_Used
        and then Is_Optional_Type (Typ)
        and then Base_Type (Typ) = First_Subtype_Wrapper (Parent_Type)
        and then Is_Deferred_Derivation (Derived_Type)
      then
         return First_Subtype_Wrapper (Derived_Type);
      else
         return Empty;
      end if;
   end Derived_Optional_Type;

   -------------------------
   -- Expand_Inline_Check --
   -------------------------

   procedure Expand_Inline_Check (N : Node_Id) is
      Loc  : constant Source_Ptr := Sloc (N);
      Pref : Node_Id;

   begin
      if Nkind (N) /= N_Selected_Component
        or else not Do_Optional_Value_Check (N)
      then
         return;
      end if;

      Pref := Prefix (N);

      --  An atomic or volatile object is written as a whole after the call

      if Is_Volatile_Optional (Pref) and then Is_Out_Actual_Value (N) then
         Capture_Volatile_Actual (Pref);
      end if;

      if Access_Checks_Suppressed
           (if Is_Entity_Name (Pref) then Entity (Pref) else Etype (Pref))
      then
         return;
      end if;

      --  The prefix is evaluated once, for the check and for the value (as
      --  in Checks.Generate_Discriminant_Check)

      if Is_Volatile_Optional (Pref) then
         Capture_Optional_Operand (Pref);

      elsif Is_Entity_Name (Pref) then
         null;

      elsif Nkind (Pref) /= N_Selected_Component
        or else not Is_Entity_Name (Prefix (Pref))
      then
         Force_Evaluation (Pref, Name_Req => True);
      end if;

      Insert_Action (N,
        Make_Raise_Constraint_Error (Loc,
          Condition =>
            Make_Op_Not (Loc,
              Right_Opnd =>
                Make_Inline_Has (Duplicate_Subexpr_No_Checks (Pref))),
          Reason    => CE_Access_Check_Failed));
   end Expand_Inline_Check;

   -----------------------------------
   -- Expand_Inline_Null_Assignment --
   -----------------------------------

   procedure Expand_Inline_Null_Assignment (N : Node_Id) is
      Loc : constant Source_Ptr := Sloc (N);
      Lhs : Node_Id;
      Rhs : Node_Id;
      Tmp : Entity_Id;

   begin
      --  An atomic or volatile object is written as a whole. Generate:
      --    Tmp : constant TNI := (_h => False, _v => <>);
      --    X := Tmp;

      if Is_Volatile_Optional (Name (N)) then
         Tmp := Make_Temporary (Loc, 'T');
         Insert_Action (N,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Tmp,
             Constant_Present    => True,
             Object_Definition   =>
               New_Occurrence_Of (Etype (Name (N)), Loc),
             Expression          => Make_Null (Loc)));
         Lhs := Relocate_Node (Name (N));
         Rhs := New_Occurrence_Of (Tmp, Loc);

      --  Generate:
      --    X._h := False;

      else
         Lhs := Make_Inline_Has (Relocate_Node (Name (N)));
         Rhs := New_Occurrence_Of (Standard_False, Loc);
      end if;

      Set_Assignment_OK (Lhs);
      Rewrite (N,
        Make_Assignment_Statement (Loc,
          Name       => Lhs,
          Expression => Rhs));
      Analyze (N);
   end Expand_Inline_Null_Assignment;

   ---------------------------
   -- Expand_Mixed_Equality --
   ---------------------------

   function Expand_Mixed_Equality (N : Node_Id) return Boolean is
      Typ : constant Entity_Id := Etype (N);
      Opt : Node_Id;
      Val : Node_Id;

   begin
      if not Is_Mixed_Optional_Equality (N) then
         return False;
      end if;

      --  Each operand is evaluated once (both are evaluated, the order of
      --  evaluation of the operands of an equality is arbitrary)

      Mixed_Operands (N, Opt, Val);

      if Opt = Left_Opnd (N) then
         Capture_Optional_Operand (Opt);
         Remove_Side_Effects (Val);
      else
         Remove_Side_Effects (Val);
         Capture_Optional_Operand (Opt);
      end if;

      Rewrite (N, Make_Mixed_Equality (N));
      Analyze_And_Resolve (N, Typ);
      return True;
   end Expand_Mixed_Equality;

   ---------------------------
   -- Expand_Move_Attribute --
   ---------------------------

   procedure Expand_Move_Attribute (N : Node_Id) is
      Loc : constant Source_Ptr := Sloc (N);
      Typ : constant Entity_Id  := Etype (N);
      W   : constant Entity_Id  := Base_Type (Typ);

      function Hoistable return Boolean;
      --  True if N is a component of an aggregate (possibly of a subaggregate,
      --  through qualified expressions) that is evaluated once, not in an
      --  iterated component association or a quantified expression, where
      --  the prefix could denote a different object at each evaluation

      function Move_Call (Obj : Node_Id; Check : Boolean) return Node_Id;
      --  Return the call TNIM (Obj, Check)

      ---------------
      -- Hoistable --
      ---------------

      function Hoistable return Boolean is
         Agg : Boolean := False;
         P   : Node_Id := Parent (N);

      begin
         while Nkind (P) in N_Aggregate
                          | N_Component_Association
                          | N_Qualified_Expression
         loop
            Agg := Agg or else Nkind (P) = N_Aggregate;
            P := Parent (P);
         end loop;

         if not Agg then
            return False;
         end if;

         while Present (P) loop
            if Nkind (P) in N_Iterated_Component_Association
                          | N_Iterated_Element_Association
                          | N_Quantified_Expression
            then
               return False;

            elsif Nkind (P) in N_Statement_Other_Than_Procedure_Call
                             | N_Procedure_Call_Statement
                             | N_Declaration
                             | N_Later_Decl_Item
            then
               return True;
            end if;

            P := Parent (P);
         end loop;

         return True;
      end Hoistable;

      ---------------
      -- Move_Call --
      ---------------

      function Move_Call (Obj : Node_Id; Check : Boolean) return Node_Id is
      begin
         return
           Make_Function_Call (Loc,
             Name                   =>
               New_Occurrence_Of (Optional_Wrapper_Move (W), Loc),
             Parameter_Associations => New_List (
               Obj,
               New_Occurrence_Of (Boolean_Literals (Check), Loc)));
      end Move_Call;

      --  Local variables

      Check : constant Boolean := Pins_Enabled;
      Tmp   : Entity_Id;

   --  Start of processing for Expand_Move_Attribute

   begin
      --  A component of an aggregate: the value is moved into a temporary
      --  before the evaluation of the aggregate, then from the temporary
      --  into the component, which cannot fail; such components are built
      --  after the others (see Order_Aggregate_Moves). The aggregate may be
      --  built in place, in an object (or the block of an optional object)
      --  that is not finalized if the evaluation of another component (or a
      --  check of the move) raises an exception: the moved value is then
      --  finalized with the temporary, by the transient scope of the
      --  construct, and is not lost. Generate:

      --    Tmp : TNI := TNIM (X, C);    --  before the construct
      --    ... TNIM (Tmp, False) ...    --  the component

      if Hoistable then
         Tmp := Make_Temporary (Loc, 'M', N);

         Insert_Action (N,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Tmp,
             Object_Definition   => New_Occurrence_Of (W, Loc),
             Expression          =>
               Move_Call (Relocate_Node (Prefix (N)), Check)));

         Rewrite (N, Move_Call (New_Occurrence_Of (Tmp, Loc), False));

      --  Generate:
      --    TNIM (X, C)

      else
         Rewrite (N, Move_Call (Relocate_Node (Prefix (N)), Check));
      end if;

      Analyze_And_Resolve (N, Typ);
   end Expand_Move_Attribute;

   --------------------------------
   -- Expand_Optional_Assignment --
   --------------------------------

   procedure Expand_Optional_Assignment (N : Node_Id) is
      Loc : constant Source_Ptr := Sloc (N);
      Lhs : constant Node_Id    := Name (N);
      Rhs : constant Node_Id    := Expression (N);
      W   : constant Entity_Id  := Base_Type (Etype (Lhs));
      Ptr : constant Entity_Id  := Optional_Access_Type (W);

      function Assign (Target : Node_Id; Expr : Node_Id) return Node_Id;
      --  Build the assignment statement Target := Expr, Target being a
      --  component of a wrapper.

      procedure Check_Predicate;
      --  Insert the check of the predicate of the target, if any (RM 3.2.4,
      --  5.2(11)): it comes before the assignment, so that the target keeps
      --  its value if the check fails. Called when Rhs may be evaluated again.

      procedure Defer_Abort;
      --  Rewrite N, the expanded assignment, as a block where abort is
      --  deferred (RM 9.8(11): an assignment operation to an object with a
      --  controlled part is abort-deferred), as for an assignment of a
      --  controlled type (see Exp_Ch5.Expand_N_Assignment_Statement): the
      --  deep copy of the source, with the user-defined Adjust procedures of
      --  its parts, and the finalization of the old value of the target. An
      --  abort could otherwise leave a partial copy, which would leak.

      function Swap (Src : Node_Id; Old_Id : Entity_Id) return List_Id;
      --  Build the statements Lhs._p := Src._p; Src._p := Old_Id; with abort
      --  deferred (RM 9.8(11)), so that an abort never leaves the value
      --  owned by both objects. Nothing in between can raise an exception.

      ------------
      -- Assign --
      ------------

      function Assign (Target : Node_Id; Expr : Node_Id) return Node_Id is
      begin
         Set_Assignment_OK (Target);
         return
           Make_Assignment_Statement (Loc,
             Name       => Target,
             Expression => Expr);
      end Assign;

      ---------------------
      -- Check_Predicate --
      ---------------------

      procedure Check_Predicate is
         Typ : constant Entity_Id := Etype (Lhs);
         Arg : Node_Id;

      begin
         if not Predicate_Enabled (Typ)
           or else not Predicate_Check_In_Scope (Rhs)
           or else Suppress_Assignment_Checks (N)

           --  The conversion to the subtype of the target has been checked

           or else (Nkind (Rhs) = N_Type_Conversion
                     and then Entity (Subtype_Mark (Rhs)) = Typ)

           --  So has the declaration of the variable that holds the source
           --  (see Capture_Assignment_Source)

           or else (Is_Entity_Name (Rhs)
                     and then Is_Captured_Source (Entity (Rhs), N)
                     and then Etype (Entity (Rhs)) = Typ)
         then
            return;
         end if;

         --  The null literal is resolved again, as a parameter of the
         --  predicate function.

         if Nkind (Rhs) = N_Null then
            Arg := Make_Null (Loc);
         else
            Arg := New_Copy_Tree (Rhs);
         end if;

         Insert_Action (N,
           Make_Predicate_Check (Typ, Arg), Suppress => All_Checks);
      end Check_Predicate;

      -----------------
      -- Defer_Abort --
      -----------------

      procedure Defer_Abort is
         Stmt : Node_Id;
      begin
         --  Generate:
         --    begin
         --       Abort_Defer;
         --       <N>
         --    at end
         --       Abort_Undefer_Direct;
         --    end;

         if Abort_Allowed
           and then not Restriction_Active (No_Exception_Propagation)
         then
            Stmt := Relocate_Node (N);
            Rewrite (N,
              Build_Abort_Undefer_Block (Loc,
                Stmts   => New_List (
                  Build_Runtime_Call (Loc, RE_Abort_Defer),
                  Stmt),
                Context => N));
         end if;
      end Defer_Abort;

      ----------
      -- Swap --
      ----------

      function Swap (Src : Node_Id; Old_Id : Entity_Id) return List_Id is
         Stmts : constant List_Id := New_List (
           Assign
             (Make_Component_Ref (New_Copy_Tree (Lhs)),
              Make_Component_Ref (New_Copy_Tree (Src))),
           Assign
             (Make_Component_Ref (New_Copy_Tree (Src)),
              New_Occurrence_Of (Old_Id, Loc)));

      begin
         if Abort_Allowed then
            Prepend_To (Stmts, Build_Runtime_Call (Loc, RE_Abort_Defer));
            Append_To (Stmts, Build_Runtime_Call (Loc, RE_Abort_Undefer));
         end if;

         --  Interference check: the old value of the target must not be in
         --  use. Program_Error is raised before anything is changed (the new
         --  value is finalized with the temporary that holds it).

         if Pins_Enabled then
            Prepend_To (Stmts,
              Make_Release_Check (New_Occurrence_Of (Old_Id, Loc)));
         end if;

         return Stmts;
      end Swap;

      --  Local variables

      Blk    : Node_Id;
      New_Id : Entity_Id;
      Old_Id : Entity_Id;

   --  Start of processing for Expand_Optional_Assignment

   begin
      --  Generate:
      --    TNIF (Lhs);

      --  or, for an initialization (the target has no value yet):
      --    Lhs._p := null;

      --  Interference check: the explicit release is checked before, so that
      --  Program_Error is raised before anything is changed:
      --    if Pins_In_Use /= 0 and then Lhs._p /= null then
      --       Check_Release (Lhs._p.all'Address);
      --    end if;

      if Nkind (Rhs) = N_Null then
         Check_Predicate;

         if No_Ctrl_Actions (N) or else No_Finalize_Actions (N) then
            Rewrite (N,
              Assign (Make_Component_Ref (Relocate_Node (Lhs)),
                      Make_Null (Loc)));
         else
            if Pins_Enabled then
               if not (Contains_Inline_Check (Lhs)
                        and then Is_Reevaluable (Lhs))
               then
                  Remove_Side_Effects (Lhs);
               end if;

               Insert_Action (N,
                 Make_Release_Check
                   (Make_Component_Ref (New_Copy_Tree (Lhs))),
                 Suppress => All_Checks);
            end if;

            Rewrite (N,
              Make_Procedure_Call_Statement (Loc,
                Name                   =>
                  New_Occurrence_Of (Optional_Wrapper_Finalize (W), Loc),
                Parameter_Associations => New_List (Relocate_Node (Lhs))));

            Defer_Abort;
         end if;

         Analyze (N);
         return;
      end if;

      --  The target is evaluated twice below (a name that goes through the
      --  inline check of a discriminant-dependent component is evaluated
      --  again, with the check: the copy of the source may execute user
      --  code that changes the discriminant, see Inline_Discriminant_Check)

      if not (Contains_Inline_Check (Lhs) and then Is_Reevaluable (Lhs))
      then
         Remove_Side_Effects (Lhs);
      end if;

      Old_Id := Make_Temporary (Loc, 'P');

      --  The new value is a temporary built for the statement, finalized
      --  after it: move it into the target and its old value into the
      --  temporary. Generate:

      --    declare
      --       Old : constant TNIR := Lhs._p;
      --    begin
      --       Lhs._p := Rhs._p;
      --       Rhs._p := Old;
      --    end;

      if Is_Statement_Temporary (Rhs, N) then
         Check_Predicate;
         Rewrite (N,
           Make_Block_Statement (Loc,
             Declarations               => New_List (
               Make_Object_Declaration (Loc,
                 Defining_Identifier => Old_Id,
                 Constant_Present    => True,
                 Object_Definition   => New_Occurrence_Of (Ptr, Loc),
                 Expression          =>
                   Make_Component_Ref (New_Copy_Tree (Lhs)))),
             Handled_Statement_Sequence =>
               Make_Handled_Sequence_Of_Statements (Loc,
                 Statements => Swap (Rhs, Old_Id))));

      --  Otherwise copy the new value into a temporary, then proceed as
      --  above. Generate:

      --    if Lhs'Address /= Rhs'Address then
      --       declare
      --          New : TNI := Rhs;    --  deep copy (Adjust)
      --          Old : constant TNIR := Lhs._p;
      --       begin
      --          Lhs._p := New._p;
      --          New._p := Old;
      --       end;                    --  New is finalized
      --    end if;

      --  If the copy fails, the target is unchanged. The test avoids a
      --  useless copy for a self assignment.

      else
         if not (Contains_Inline_Check (Rhs) and then Is_Reevaluable (Rhs))
         then
            Remove_Side_Effects (Rhs);
         end if;

         Check_Predicate;
         New_Id := Make_Temporary (Loc, 'N');

         Blk :=
           Make_Block_Statement (Loc,
             Declarations               => New_List (
               Make_Object_Declaration (Loc,
                 Defining_Identifier => New_Id,
                 Object_Definition   => New_Occurrence_Of (W, Loc),
                 Expression          => New_Copy_Tree (Rhs)),
               Make_Object_Declaration (Loc,
                 Defining_Identifier => Old_Id,
                 Constant_Present    => True,
                 Object_Definition   => New_Occurrence_Of (Ptr, Loc),
                 Expression          =>
                   Make_Component_Ref (New_Copy_Tree (Lhs)))),
             Handled_Statement_Sequence =>
               Make_Handled_Sequence_Of_Statements (Loc,
                 Statements =>
                   Swap (New_Occurrence_Of (New_Id, Loc), Old_Id)));

         if Statically_Different (Lhs, Rhs) then
            Rewrite (N, Blk);

         else
            Rewrite (N,
              Make_Implicit_If_Statement (N,
                Condition       =>
                  Make_Op_Ne (Loc,
                    Left_Opnd  =>
                      Make_Attribute_Reference (Loc,
                        Prefix         => New_Copy_Tree (Lhs),
                        Attribute_Name => Name_Address),
                    Right_Opnd =>
                      Make_Attribute_Reference (Loc,
                        Prefix         => New_Copy_Tree (Rhs),
                        Attribute_Name => Name_Address)),
                Then_Statements => New_List (Blk)));
         end if;

         Defer_Abort;
      end if;

      Analyze (N);
   end Expand_Optional_Assignment;

   --------------------------------
   -- Expand_Optional_Membership --
   --------------------------------

   function Expand_Optional_Membership (N : Node_Id) return Boolean is
      Loc : constant Source_Ptr := Sloc (N);
      L   : constant Node_Id    := Left_Opnd (N);
      R   : constant Node_Id    := Right_Opnd (N);
      Alt : Node_Id;
      Res : Node_Id := Empty;

      function Choice_Test (C : Node_Id) return Node_Id;
      --  Build the test of L against choice C

      function Is_Optional (E : Node_Id) return Boolean is
        (Is_Inline_Optional (Etype (E)));
      --  True if E is a scalar optional or the name of a subtype of one

      function L_Test (Test : Node_Id) return Node_Id;
      --  Build L._h and then Test, or Test if L is not optional

      function L_Value return Node_Id is
        (if Is_Optional (L)
         then Make_Inline_Value (New_Copy_Tree (L), Checked => False)
         else New_Copy_Tree (L));
      --  Build a reference to the value of L, under a test that it is not null

      -----------------
      -- Choice_Test --
      -----------------

      function Choice_Test (C : Node_Id) return Node_Id is
         Acts : constant List_Id := New_List;

         function Capture (E : Node_Id) return Node_Id;
         --  Return a copy of E, or if E has side effects a reference to a
         --  constant initialized with it, whose declaration is added to Acts:
         --  E is evaluated once, even if L is null.

         -------------
         -- Capture --
         -------------

         function Capture (E : Node_Id) return Node_Id is
            Tmp : Entity_Id;

         begin
            if Side_Effect_Free (E) and then not Is_Volatile_Optional (E) then
               return New_Copy_Tree (E);
            end if;

            Tmp := Make_Temporary (Loc, 'C');
            Append_To (Acts,
              Make_Object_Declaration (Loc,
                Defining_Identifier => Tmp,
                Constant_Present    => True,
                Object_Definition   =>
                  New_Occurrence_Of (Base_Type (Etype (E)), Loc),
                Expression          => New_Copy_Tree (E)));
            return New_Occurrence_Of (Tmp, Loc);
         end Capture;

         --  Local variables

         Lo   : Node_Id;
         Sub  : Entity_Id;
         Test : Node_Id;
         Val  : Node_Id;

      --  Start of processing for Choice_Test

      begin
         if Nkind (C) = N_Null then
            return
              Make_Op_Not (Loc,
                Right_Opnd => Make_Inline_Has (New_Copy_Tree (L)));

         elsif Is_Entity_Name (C) and then Is_Type (Entity (C)) then
            Sub := Entity (C);

            if not Is_Optional (C) then
               return L_Test (Make_In (Loc, L_Value, Relocate_Node (C)));
            end if;

            Test :=
              Make_In (Loc,
                Left_Opnd  => L_Value,
                Right_Opnd =>
                  New_Occurrence_Of (Optional_Value_Subtype (Sub), Loc));

            if Is_Optional (L) then
               Test :=
                 Make_Or_Else (Loc,
                   Left_Opnd  =>
                     Make_Op_Not (Loc,
                       Right_Opnd => Make_Inline_Has (New_Copy_Tree (L))),
                   Right_Opnd => Test);
            end if;

            --  A predicate of Sub itself, and not of the subtype of its
            --  values, applies to optional objects (as in Sub /= null).

            if Has_Predicates (Sub) then
               if No (Predicate_Function (Sub)) then
                  Error_Msg_NE
                    ("membership test of an optional object in subtype& is "
                     & "not yet supported before the subtype is frozen",
                     N, Sub);
                  return Test;
               end if;

               Val := New_Copy_Tree (L);

               if not Is_Optional (L) then
                  Val :=
                    Make_Type_Conversion (Loc,
                      Subtype_Mark =>
                        New_Occurrence_Of (Base_Type (Sub), Loc),
                      Expression   => Val);
               end if;

               Test :=
                 Make_And_Then (Loc,
                   Left_Opnd  => Test,
                   Right_Opnd => Make_Optional_Predicate_Test (Val, Sub));
            end if;

            return Test;

         elsif Nkind (C) = N_Range then
            Lo   := Capture (Low_Bound (C));
            Test :=
              L_Test
                (Make_In (Loc,
                   Left_Opnd  => L_Value,
                   Right_Opnd =>
                     Make_Range (Loc, Lo, Capture (High_Bound (C)))));

         --  A membership test uses the predefined equality (RM 4.5.2(28.1/3))

         elsif not Is_Optional (C) then
            Test := L_Test (Make_Op_Eq (Loc, L_Value, Capture (C)));

         elsif Is_Optional (L) then
            Test :=
              Make_Inline_Equality
                (Base_Type (Etype (L)), New_Copy_Tree (L), Capture (C));

         else
            Val  := Capture (C);
            Test :=
              Make_And_Then (Loc,
                Left_Opnd  => Make_Inline_Has (Val),
                Right_Opnd =>
                  Make_Op_Eq (Loc,
                    Left_Opnd  => L_Value,
                    Right_Opnd =>
                      Make_Inline_Value
                        (New_Copy_Tree (Val), Checked => False)));
         end if;

         if Is_Empty_List (Acts) then
            return Test;
         else
            return
              Make_Expression_With_Actions (Loc,
                Actions    => Acts,
                Expression => Test);
         end if;
      end Choice_Test;

      ------------
      -- L_Test --
      ------------

      function L_Test (Test : Node_Id) return Node_Id is
        (if Is_Optional (L)
         then Make_And_Then (Loc,
                Left_Opnd  => Make_Inline_Has (New_Copy_Tree (L)),
                Right_Opnd => Test)
         else Test);

   --  Start of processing for Expand_Optional_Membership

   begin
      if No (Etype (L)) or else Etype (L) = Any_Type then
         return False;

      --  A boxed optional and null or S, S being constrained. (A test with
      --  several choices is expanded into tests with one choice.) Generate:
      --    L._p = null or else L._p.all in S

      elsif No (Alternatives (N))
        and then Is_Optional_Wrapper (Etype (L))
        and then Is_Entity_Name (R)
        and then Is_Type (Entity (R))
        and then not Optional_Subtype_Within (Etype (L), Entity (R))
        and then Is_Constrained (Optional_Value_Subtype (Entity (R)))
      then
         Remove_Side_Effects (L);
         Res :=
           Make_Or_Else (Loc,
             Left_Opnd  =>
               Make_Op_Eq (Loc,
                 Left_Opnd  => Make_Component_Ref (New_Copy_Tree (L)),
                 Right_Opnd => Make_Null (Loc)),
             Right_Opnd =>
               Make_In (Loc,
                 Left_Opnd  => Make_Designated_Ref (New_Copy_Tree (L)),
                 Right_Opnd =>
                   New_Occurrence_Of
                     (Optional_Value_Subtype (Entity (R)), Loc)));

         --  A predicate of the optional subtype itself, as in Choice_Test

         if Has_Predicates (Entity (R)) then
            if No (Predicate_Function (Entity (R))) then
               Error_Msg_NE
                 ("membership test of an optional object in subtype& is not "
                  & "yet supported before the subtype is frozen",
                  N, Entity (R));
            else
               Res :=
                 Make_And_Then (Loc,
                   Left_Opnd  => Res,
                   Right_Opnd =>
                     Make_Optional_Predicate_Test
                       (New_Copy_Tree (L), Entity (R)));
            end if;
         end if;

         if Nkind (N) = N_Not_In then
            Res := Make_Op_Not (Loc, Right_Opnd => Res);
         end if;

         Rewrite (N, Res);
         Analyze_And_Resolve (N, Standard_Boolean);
         return True;

      elsif No (Alternatives (N)) then
         if not Is_Optional (L) and then not Is_Optional (Right_Opnd (N)) then
            return False;
         end if;

      elsif not Is_Optional (L) then
         Alt := First (Alternatives (N));
         while Present (Alt) and then not Is_Optional (Alt) loop
            Next (Alt);
         end loop;

         if No (Alt) then
            return False;
         end if;
      end if;

      Capture_Optional_Operand (L);

      if No (Alternatives (N)) then
         Res := Choice_Test (Right_Opnd (N));

      else
         Alt := First (Alternatives (N));
         while Present (Alt) loop
            Evolve_Or_Else (Res, Choice_Test (Alt));
            Next (Alt);
         end loop;
      end if;

      if Nkind (N) = N_Not_In then
         Res := Make_Op_Not (Loc, Right_Opnd => Res);
      end if;

      Rewrite (N, Res);
      Analyze_And_Resolve (N, Standard_Boolean);
      return True;
   end Expand_Optional_Membership;

   -------------------------------
   -- Expand_Optional_Put_Image --
   -------------------------------

   procedure Expand_Optional_Put_Image (N : Node_Id) is
      Loc  : constant Source_Ptr := Sloc (N);
      Sink : constant Node_Id    := First (Expressions (N));
      Item : constant Node_Id    := Next (Sink);

   begin
      Remove_Side_Effects (Sink);
      Convert_To_Full_Optional (Item);
      Capture_Optional_Operand (Item);

      Rewrite (N,
        Make_If_Statement (Loc,
          Condition       => Make_Inline_Has (New_Copy_Tree (Item)),
          Then_Statements => New_List (
            Make_Attribute_Reference (Loc,
              Prefix         =>
                New_Occurrence_Of (Optional_Value_Type (Etype (Item)), Loc),
              Attribute_Name => Name_Put_Image,
              Expressions    => New_List (
                New_Copy_Tree (Sink),
                Make_Inline_Value
                  (New_Copy_Tree (Item), Checked => False)))),
          Else_Statements => New_List (
            Make_Procedure_Call_Statement (Loc,
              Name                   =>
                New_Occurrence_Of (RTE (RE_Put_UTF_8), Loc),
              Parameter_Associations => New_List (
                Convert_To
                  (Class_Wide_Type (RTE (RE_Root_Buffer_Type)),
                   New_Copy_Tree (Sink)),
                Make_String_Literal (Loc, "NULL"))))));
      Analyze (N);
   end Expand_Optional_Put_Image;

   ------------------------------
   -- Expand_Optional_Equality --
   ------------------------------

   procedure Expand_Optional_Equality (N : Node_Id) is
      Loc : constant Source_Ptr := Sloc (N);
      Typ : constant Entity_Id  := Etype (N);
      L   : constant Node_Id    := Left_Opnd (N);
      R   : constant Node_Id    := Right_Opnd (N);

      Value_Eq : Node_Id;

   begin
      Convert_To_Full_Optional (L);
      Convert_To_Full_Optional (R);

      --  A scalar optional: not L._h, or the comparison of the two records

      if Is_Inline_Optional (Base_Type (Etype (L))) then
         if Nkind (R) = N_Null then
            Rewrite (N,
              Make_Op_Not (Loc,
                Right_Opnd => Make_Inline_Has (Relocate_Node (L))));

         elsif Nkind (L) = N_Null then
            Rewrite (N,
              Make_Op_Not (Loc,
                Right_Opnd => Make_Inline_Has (Relocate_Node (R))));

         else
            Capture_Optional_Operand (L);
            Capture_Optional_Operand (R);
            Rewrite (N,
              Make_Inline_Equality
                (Base_Type (Etype (L)), L, R, Primitive => True));
         end if;

      --  Generate:
      --    L._p = null

      elsif Nkind (R) = N_Null then
         Rewrite (N,
           Make_Op_Eq (Loc,
             Left_Opnd  => Make_Component_Ref (Relocate_Node (L)),
             Right_Opnd => Make_Null (Loc)));

      elsif Nkind (L) = N_Null then
         Rewrite (N,
           Make_Op_Eq (Loc,
             Left_Opnd  => Make_Component_Ref (Relocate_Node (R)),
             Right_Opnd => Make_Null (Loc)));

      --  For an array type, the values are compared with the primitive
      --  equality of the array type, which may be user-defined (as in a
      --  comparison of two values of the designated type), whereas the
      --  equality function of the wrapper uses the predefined equality of
      --  the array type, as for a component of an enclosing type. Generate:

      --    (if L._p = null or else R._p = null then L._p = R._p
      --     else L._p.all = R._p.all)

      elsif Is_Array_Type (Optional_Designated_Type (Etype (L))) then
         Remove_Side_Effects (L);
         Remove_Side_Effects (R);

         --  The primitive equality of the array type, if user-defined (in
         --  the source, an equality that is not primitive can be visible
         --  instead; this case is not handled).

         --  An abstract one is only reached in an instance (see Check_
         --  Abstract_Equality): the predefined one is then used, as for two
         --  values of an array type.

         Value_Eq := Empty;

         if not Has_Abstract_Equality (Optional_Designated_Type (Etype (L)))
         then
            Value_Eq :=
              Build_Eq_Call
                (Optional_Designated_Type (Etype (L)), Loc,
                 Make_Designated_Ref (New_Copy_Tree (L)),
                 Make_Designated_Ref (New_Copy_Tree (R)));
         end if;

         --  The predefined equality of an array type that is not frozen yet,
         --  in the equality function of an enclosing type for example: a
         --  comparison of the values would freeze it there, with the freeze
         --  actions of its own scope. The function of the wrapper gives the
         --  same result, and its body is built when the array type is frozen.

         if No (Value_Eq)
           and then not Is_Frozen (Optional_Designated_Type (Etype (L)))
         then
            Rewrite (N,
              Make_Optional_Equality_Call
                (Etype (L), Relocate_Node (L), Relocate_Node (R)));
            Analyze_And_Resolve (N, Typ);
            return;
         end if;

         if No (Value_Eq) then
            Value_Eq :=
              Make_Op_Eq (Loc,
                Left_Opnd  => Make_Designated_Ref (New_Copy_Tree (L)),
                Right_Opnd => Make_Designated_Ref (New_Copy_Tree (R)));
         end if;

         Rewrite (N,
           Make_If_Expression (Loc,
             Expressions => New_List (
               Make_Or_Else (Loc,
                 Left_Opnd  =>
                   Make_Op_Eq (Loc,
                     Left_Opnd  => Make_Component_Ref (New_Copy_Tree (L)),
                     Right_Opnd => Make_Null (Loc)),
                 Right_Opnd =>
                   Make_Op_Eq (Loc,
                     Left_Opnd  => Make_Component_Ref (New_Copy_Tree (R)),
                     Right_Opnd => Make_Null (Loc))),
               Make_Op_Eq (Loc,
                 Left_Opnd  => Make_Component_Ref (New_Copy_Tree (L)),
                 Right_Opnd => Make_Component_Ref (New_Copy_Tree (R))),
               Value_Eq)));

      --  Generate:
      --    TNIE (L, R)

      else
         Rewrite (N,
           Make_Optional_Equality_Call
             (Etype (L), Relocate_Node (L), Relocate_Node (R)));
      end if;

      Analyze_And_Resolve (N, Typ);
   end Expand_Optional_Equality;

   ------------------------------------
   -- Expand_Owned_Source_Assignment --
   ------------------------------------

   procedure Expand_Owned_Source_Assignment (N : Node_Id) is
      Loc : constant Source_Ptr := Sloc (N);
      Lhs : constant Node_Id    := Name (N);
      Rhs : constant Node_Id    := Expression (N);
      Tmp : constant Entity_Id  := Make_Temporary (Loc, 'S', Rhs);

   begin
      --  Generate:
      --    declare
      --       Tmp : <type of Rhs> := Rhs;
      --    begin
      --       Lhs := Tmp;
      --    end;

      --  The new assignment is not processed again: its source is a part of
      --  a stand-alone object that is not reached through a dereference.

      Rewrite (N,
        Make_Block_Statement (Loc,
          Declarations               => New_List (
            Make_Object_Declaration (Loc,
              Defining_Identifier => Tmp,
              Object_Definition   => New_Occurrence_Of (Etype (Rhs), Loc),
              Expression          => Rhs)),
          Handled_Statement_Sequence =>
            Make_Handled_Sequence_Of_Statements (Loc,
              Statements => New_List (
                Make_Assignment_Statement (Loc,
                  Name       => Lhs,
                  Expression => New_Occurrence_Of (Tmp, Loc))))));

      Analyze (N);
   end Expand_Owned_Source_Assignment;

   ---------------------------------------
   -- Expand_Scalar_Optional_Conversion --
   ---------------------------------------

   function Expand_Scalar_Optional_Conversion (N : Node_Id) return Boolean is
      Loc     : constant Source_Ptr := Sloc (N);
      Operand : constant Node_Id    := Expression (N);
      Typ     : constant Entity_Id  := Etype (N);

      Conv : Node_Id;
      Res  : Entity_Id;
      S    : Entity_Id;
      Val  : Entity_Id;

   begin
      if not Is_Inline_Optional (Typ) then
         return False;

      elsif Is_Scalar_Type (Etype (Operand)) then
         Rewrite (N, Make_Inline_Aggregate (Relocate_Node (Operand)));
         Analyze_And_Resolve (N, Typ);
         return True;

      elsif not Is_Scalar_Optional_Conversion (Typ, Etype (Operand)) then
         return False;

      --  A view conversion is handled with the call (Exp_Ch6.Expand_Actuals).
      --  In any other context, for example an object renaming, a conversion
      --  denotes a value.

      elsif Is_Actual_Out_Or_In_Out_Parameter (N) then
         return True;
      end if;

      --  The operand is always copied, even if it is a variable: the predicate
      --  of the target could change it between the check and the assignment.

      S   := Optional_Value_Subtype (Typ);
      Val := Make_Temporary (Loc, 'R', Operand);
      Res := Make_Temporary (Loc, 'C');

      --  This conversion does not come from the source and does not check the
      --  predicate of S, nor the range of S if the representation of an
      --  enumeration type changes. The assignment does, once and also where
      --  the check of a conversion would be omitted (for example in an
      --  initialization procedure).

      Conv :=
        Make_Type_Conversion (Loc,
          Subtype_Mark => New_Occurrence_Of (S, Loc),
          Expression   =>
            Make_Inline_Value
              (New_Occurrence_Of (Val, Loc), Checked => False));

      Insert_Actions (N, New_List (
        Make_Object_Declaration (Loc,
          Defining_Identifier => Val,
          Constant_Present    => True,
          Object_Definition   =>
            New_Occurrence_Of (Base_Type (Etype (Operand)), Loc),
          Expression          => Relocate_Node (Operand)),

        Make_Object_Declaration (Loc,
          Defining_Identifier => Res,
          Object_Definition   => New_Occurrence_Of (Typ, Loc),
          Expression          => Make_Null (Loc)),

        Make_If_Statement (Loc,
          Condition       => Make_Inline_Has (New_Occurrence_Of (Val, Loc)),
          Then_Statements => New_List (
            Make_Assignment_Statement (Loc,
              Name       => New_Occurrence_Of (Res, Loc),
              Expression => Make_Inline_Aggregate (Conv))))));

      Rewrite (N, New_Occurrence_Of (Res, Loc));
      Analyze_And_Resolve (N, Typ);
      return True;
   end Expand_Scalar_Optional_Conversion;

   -------------------------------
   -- First_Operation_Candidate --
   -------------------------------

   function First_Operation_Candidate (T : Entity_Id) return Entity_Id is
     (if Null_Inclusions_Used and then Present (First_Subtype_Wrapper (T))
      then First_Entity (Scope (T))
      else Empty);

   ---------------------------
   -- First_Subtype_Wrapper --
   ---------------------------

   function First_Subtype_Wrapper (Typ : Entity_Id) return Entity_Id is
      First : constant Entity_Id := First_Subtype (Typ);
      W     : Entity_Id          := Optional_Wrapper (First);

   begin
      if No (W) and then Present (Incomplete_View (First)) then
         W := Optional_Wrapper (Incomplete_View (First));
      end if;

      if No (W)
        and then Is_Private_Type (First)
        and then Present (Full_View (First))
      then
         W := Optional_Wrapper (Full_View (First));
      end if;

      return (if Present (W) then Base_Type (W) else Empty);
   end First_Subtype_Wrapper;

   ---------------------
   -- Formal_Ancestor --
   ---------------------

   function Formal_Ancestor (Derived_Type : Entity_Id) return Entity_Id is
      function Parent_Mark (Decl : Node_Id) return Node_Id;
      --  Return the name of the parent type in Decl, the original declaration
      --  of a derived type or of a formal derived type, otherwise Empty.

      -----------------
      -- Parent_Mark --
      -----------------

      function Parent_Mark (Decl : Node_Id) return Node_Id is
      begin
         if Nkind (Decl) = N_Full_Type_Declaration
           and then Nkind (Type_Definition (Decl)) = N_Derived_Type_Definition
         then
            return Subtype_Indication (Type_Definition (Decl));

         elsif Nkind (Decl) = N_Formal_Type_Declaration
           and then Nkind (Formal_Type_Definition (Decl)) =
                      N_Formal_Derived_Type_Definition
         then
            return Subtype_Mark (Formal_Type_Definition (Decl));

         else
            return Empty;
         end if;
      end Parent_Mark;

      --  Local variables

      Decl : constant Node_Id := Original_Node (Parent (Derived_Type));
      E    : Entity_Id;
      Ind  : Node_Id := Empty;

      Formal_Found : Boolean := False;
      --  True if a formal type, or the subtype that stands for its actual, has
      --  been found.

   --  Start of processing for Formal_Ancestor

   begin
      --  In an instance, Derived_Type may itself be the subtype that stands
      --  for the actual of a formal type.

      if Nkind (Decl) = N_Subtype_Declaration
        and then Present (Generic_Parent_Type (Decl))
      then
         E := Generic_Parent_Type (Decl);

      else
         Ind := Parent_Mark (Decl);

         if No (Ind) then
            return Empty;
         end if;
      end if;

      --  Look through the subtypes declared in the generic unit, and through
      --  the formal types: the ancestor of a formal type may be a formal type
      --  of the same unit or of an enclosing one, which has itself been
      --  replaced by its actual if the latter is an instance.

      loop
         if Present (Ind) then
            if Nkind (Ind) = N_Subtype_Indication then
               Ind := Subtype_Mark (Ind);
            end if;

            if not Is_Entity_Name (Ind) or else No (Entity (Ind)) then
               return Empty;
            end if;

            E := Entity (Ind);
         end if;

         if Is_Generic_Type (E) then
            Formal_Found := True;
            Ind := Parent_Mark (Original_Node (Parent (E)));

            if No (Ind) then
               return Etype (Base_Type (E));
            end if;

         elsif Nkind (Parent (E)) /= N_Subtype_Declaration then
            return (if Formal_Found then E else Empty);

         --  In an instance, the attribute is already the ancestor, unless that
         --  is the actual of another formal type.

         elsif Present (Generic_Parent_Type (Parent (E))) then
            Formal_Found := True;
            Ind := Empty;
            E   := Generic_Parent_Type (Parent (E));

         --  Another subtype, or a derived type with a constraint, whose
         --  declaration has been rewritten as that of a subtype.

         elsif Nkind (Original_Node (Parent (E))) = N_Subtype_Declaration then
            Ind := Subtype_Indication (Parent (E));

         else
            return (if Formal_Found then E else Empty);
         end if;
      end loop;
   end Formal_Ancestor;

   ---------------------------
   -- Has_Abstract_Equality --
   ---------------------------

   function Has_Abstract_Equality (Typ : Entity_Id) return Boolean is
      Eq : constant Entity_Id := Get_User_Defined_Equality (Base_Type (Typ));
   begin
      return Present (Eq) and then Is_Abstract_Subprogram (Eq);
   end Has_Abstract_Equality;

   -------------------------------
   -- Has_Default_Optional_Part --
   -------------------------------

   function Has_Default_Optional_Part
     (Typ  : Entity_Id;
      Attr : Attribute_Id) return Boolean
   is
      T      : constant Entity_Id := Underlying_Type (Typ);
      Comp   : Entity_Id;
      Ignore : Node_Id;

   begin
      if No (T) then
         return False;

      elsif Is_Inline_Optional (T) then
         return Attr in Attribute_Input
                      | Attribute_Output
                      | Attribute_Read
                      | Attribute_Write;

      elsif Is_Optional_Type (T) then
         return True;

      elsif not Is_Record_Type (T) and then not Is_Array_Type (T) then
         return False;
      end if;

      --  An attribute specified for the type replaces the default one

      case Attr is
         when Attribute_Read =>
            if Has_Stream_Attribute_Definition
                 (T, TSS_Stream_Read, Ignore, At_Any_Place => True)
            then
               return False;
            end if;

         when Attribute_Write =>
            if Has_Stream_Attribute_Definition
                 (T, TSS_Stream_Write, Ignore, At_Any_Place => True)
            then
               return False;
            end if;

         --  The default Input and Output call Read and Write

         when Attribute_Input =>
            if Has_Stream_Attribute_Definition
                 (T, TSS_Stream_Input, Ignore, At_Any_Place => True)
              or else Has_Stream_Attribute_Definition
                        (T, TSS_Stream_Read, Ignore, At_Any_Place => True)
            then
               return False;
            end if;

         when Attribute_Output =>
            if Has_Stream_Attribute_Definition
                 (T, TSS_Stream_Output, Ignore, At_Any_Place => True)
              or else Has_Stream_Attribute_Definition
                        (T, TSS_Stream_Write, Ignore, At_Any_Place => True)
            then
               return False;
            end if;

         --  The image attributes call Put_Image

         when others =>
            if Present (Get_Rep_Item (T, Name_Put_Image)) then
               return False;
            end if;
      end case;

      if Is_Array_Type (T) then
         return Has_Default_Optional_Part (Component_Type (T), Attr);
      end if;

      Comp := First_Component (T);
      while Present (Comp) loop
         if Has_Default_Optional_Part (Etype (Comp), Attr) then
            return True;
         end if;

         Next_Component (Comp);
      end loop;

      return False;
   end Has_Default_Optional_Part;

   ----------------------------------------
   -- Has_Dependent_Optional_Dereference --
   ----------------------------------------

   function Has_Dependent_Optional_Dereference (N : Node_Id) return Boolean
   is
      Elmt  : Elmt_Id;
      Names : constant Elist_Id := New_Elmt_List;

   begin
      Collect_Dependent_Names (N, Names);

      Elmt := First_Elmt (Names);
      while Present (Elmt) loop
         if Has_Optional_Dereference (Node (Elmt)) then
            return True;
         end if;

         Next_Elmt (Elmt);
      end loop;

      return False;
   end Has_Dependent_Optional_Dereference;

   ----------------------------
   -- Has_Inherited_Optional --
   ----------------------------

   function Has_Inherited_Optional (Subp : Entity_Id) return Boolean is
      function Differs (T1, T2 : Entity_Id) return Boolean;
      --  True if T1 and T2 are different optional wrappers, or anonymous
      --  access types designating them

      -------------
      -- Differs --
      -------------

      function Differs (T1, T2 : Entity_Id) return Boolean is
        (if Ekind (T1) = E_Anonymous_Access_Type
           and then Ekind (T2) = E_Anonymous_Access_Type
         then Differs (Designated_Type (T1), Designated_Type (T2))
         else Is_Optional_Type (T1)
           and then Is_Optional_Type (T2)
           and then Base_Type (T1) /= Base_Type (T2));

      --  Local variables

      Called : constant Entity_Id := Called_Subprogram (Subp);
      F      : Entity_Id;
      P      : Entity_Id;

   --  Start of processing for Has_Inherited_Optional

   begin
      if No (Called) then
         return False;

      elsif Ekind (Subp) = E_Function
        and then Differs (Etype (Subp), Etype (Called))
      then
         return True;
      end if;

      F := First_Formal (Subp);
      P := First_Formal (Called);
      while Present (F) and then Present (P) loop
         if Differs (Etype (F), Etype (P)) then
            return True;
         end if;

         Next_Formal (F);
         Next_Formal (P);
      end loop;

      return False;
   end Has_Inherited_Optional;

   ----------------------
   -- Has_Inline_Value --
   ----------------------

   function Has_Inline_Value (N : Node_Id) return Boolean is
      function Check_Node (Nod : Node_Id) return Traverse_Result is
        (if Is_Inline_Value (Nod) then Abandon else OK);

      function Check_Tree is new Traverse_Func (Check_Node);

   begin
      return Optional_Objects_Used and then Check_Tree (N) = Abandon;
   end Has_Inline_Value;

   -------------------------
   -- Has_Optional_Interp --
   -------------------------

   function Has_Optional_Interp
     (N           : Node_Id;
      Inline_Only : Boolean := False) return Boolean
   is
      function Is_Match (T : Entity_Id) return Boolean is
        (if Inline_Only then Is_Inline_Optional (T) else Is_Optional_Type (T));

      I  : Interp_Index;
      It : Interp;

   begin
      if No (N) then
         return False;

      elsif not Is_Overloaded (N) then
         return Present (Etype (N)) and then Is_Match (Etype (N));
      end if;

      Get_First_Interp (N, I, It);
      while Present (It.Typ) loop
         if Is_Match (It.Typ) then
            return True;
         end if;

         Get_Next_Interp (I, It);
      end loop;

      return False;
   end Has_Optional_Interp;

   -------------------------------
   -- Has_Other_Optional_Interp --
   -------------------------------

   function Has_Other_Optional_Interp
     (N     : Node_Id;
      Typ   : Entity_Id;
      Found : Entity_Id) return Boolean
   is
      I  : Interp_Index;
      It : Interp;

   begin
      if Optional_Objects_Used then
         Get_First_Interp (N, I, It);
         while Present (It.Typ) loop
            if Is_Inline_Optional (It.Typ)
              and then Optional_Types_Compatible (Typ, It.Typ)
              and then Base_Type (Optional_Value_Type (It.Typ)) /=
                         Base_Type (Found)
            then
               return True;
            end if;

            Get_Next_Interp (I, It);
         end loop;
      end if;

      return False;
   end Has_Other_Optional_Interp;

   -------------------------
   -- Has_No_Side_Effects --
   -------------------------

   function Has_No_Side_Effects (N : Node_Id) return Boolean is
      function All_OK (L : List_Id) return Boolean;
      --  True if Has_No_Side_Effects holds for every element of L

      ------------
      -- All_OK --
      ------------

      function All_OK (L : List_Id) return Boolean is
         Elmt : Node_Id := First (L);

      begin
         while Present (Elmt) loop
            if not Has_No_Side_Effects (Elmt) then
               return False;
            end if;

            Next (Elmt);
         end loop;

         return True;
      end All_OK;

   --  Start of processing for Has_No_Side_Effects

   begin
      if No (N) then
         return True;

      --  The components of an aggregate are analyzed only when it is
      --  resolved: an expression that has not been analyzed (that has no
      --  type yet) may be a call.

      elsif Nkind (N) in N_Subexpr
        and then (Is_Overloaded (N) or else No (Etype (N)))
      then
         return False;
      end if;

      case Nkind (N) is
         when N_Character_Literal
            | N_Integer_Literal
            | N_Null
            | N_Real_Literal
            | N_String_Literal
         =>
            return True;

         --  An object, not a parameterless call

         when N_Expanded_Name
            | N_Identifier
         =>
            return Present (Entity (N))
              and then (Is_Object (Entity (N))
                         or else Is_Type (Entity (N))
                         or else Ekind (Entity (N)) in E_Enumeration_Literal
                                                     | E_Named_Integer
                                                     | E_Named_Real);

         when N_Selected_Component =>
            return Present (Entity (Selector_Name (N)))
              and then Ekind (Entity (Selector_Name (N))) in E_Component
                                                           | E_Discriminant
              and then Has_No_Side_Effects (Prefix (N));

         when N_Explicit_Dereference =>
            return Has_No_Side_Effects (Prefix (N));

         when N_Indexed_Component =>
            return Has_No_Side_Effects (Prefix (N))
              and then All_OK (Expressions (N));

         when N_Slice =>
            return Has_No_Side_Effects (Prefix (N))
              and then Has_No_Side_Effects (Discrete_Range (N));

         when N_Range =>
            return Has_No_Side_Effects (Low_Bound (N))
              and then Has_No_Side_Effects (High_Bound (N));

         when N_Qualified_Expression
            | N_Type_Conversion
            | N_Unchecked_Type_Conversion
         =>
            return Has_No_Side_Effects (Expression (N));

         --  A predefined operator

         when N_Op =>
            return Present (Entity (N))
              and then Ekind (Entity (N)) = E_Operator
              and then Has_No_Side_Effects (Right_Opnd (N))
              and then (Nkind (N) in N_Unary_Op
                         or else Has_No_Side_Effects (Left_Opnd (N)));

         when N_Short_Circuit =>
            return Has_No_Side_Effects (Left_Opnd (N))
              and then Has_No_Side_Effects (Right_Opnd (N));

         when N_If_Expression =>
            return All_OK (Expressions (N));

         --  Value attributes

         when N_Attribute_Reference =>
            case Get_Attribute_Id (Attribute_Name (N)) is
               when Attribute_Alignment
                  | Attribute_Component_Size
                  | Attribute_First
                  | Attribute_Last
                  | Attribute_Length
                  | Attribute_Max
                  | Attribute_Min
                  | Attribute_Object_Size
                  | Attribute_Pos
                  | Attribute_Pred
                  | Attribute_Size
                  | Attribute_Succ
                  | Attribute_Val
               =>
                  return Has_No_Side_Effects (Prefix (N))
                    and then All_OK (Expressions (N));

               when others =>
                  return False;
            end case;

         --  Function calls, allocators, aggregates (whose components are
         --  analyzed only when they are resolved, and which may call
         --  Initialize for <>), and any other construct.

         when others =>
            return False;
      end case;
   end Has_No_Side_Effects;

   --------------------------------
   -- Has_Effective_Optional_Use --
   --------------------------------

   function Has_Effective_Optional_Use (N : Node_Id) return Boolean is
      Next_N : constant Node_Id :=
        (if Is_List_Member (N) then Next (N) else Empty);
   begin
      return Null_Inclusions_Used
        and then Nkind (N) = N_Use_Type_Clause
        and then Nkind (Next_N) = N_Use_Type_Clause
        and then not Comes_From_Source (Next_N)
        and then Is_Effective_Use_Clause (Next_N);
   end Has_Effective_Optional_Use;

   -----------------
   -- Has_Actions --
   -----------------

   function Has_Actions (N : Node_Id) return Boolean is
      Found : Boolean := False;

      function Visit (Nod : Node_Id) return Traverse_Result;
      --  Look for a non-empty list of actions

      -----------
      -- Visit --
      -----------

      function Visit (Nod : Node_Id) return Traverse_Result is
      begin
         case Nkind (Nod) is
            when N_And_Then
               | N_Case_Expression_Alternative
               | N_Expression_With_Actions
               | N_Or_Else
            =>
               Found := Is_Non_Empty_List (Actions (Nod));

            when N_If_Expression =>
               Found := Is_Non_Empty_List (Then_Actions (Nod))
                 or else Is_Non_Empty_List (Else_Actions (Nod));

            when others =>
               null;
         end case;

         return (if Found then Abandon else OK);
      end Visit;

      procedure Search is new Traverse_Proc (Visit);

   begin
      Search (N);
      return Found;
   end Has_Actions;

   ------------------------------
   -- Has_Optional_Dereference --
   ------------------------------

   function Has_Optional_Dereference (N : Node_Id) return Boolean is
      P : Node_Id := N;

   begin
      loop
         case Nkind (P) is
            when N_Explicit_Dereference =>
               if Is_Optional_Dereference (P) then
                  return True;
               end if;

               P := Prefix (P);

            when N_Attribute_Reference
               | N_Indexed_Component
               | N_Selected_Component
               | N_Slice
            =>
               P := Prefix (P);

            when N_Qualified_Expression
               | N_Type_Conversion
               | N_Unchecked_Type_Conversion
            =>
               P := Expression (P);

            when others =>
               return False;
         end case;
      end loop;
   end Has_Optional_Dereference;

   -----------------------------
   -- Has_Optional_Invariants --
   -----------------------------

   function Has_Optional_Invariants (Typ : Entity_Id) return Boolean is
   begin
      return Null_Inclusions_Used
        and then Is_Optional_Type (Typ)
        and then Has_Invariants (Invariant_Value_Type (Typ));
   end Has_Optional_Invariants;

   ----------------------
   -- Has_Removed_Null --
   ----------------------

   function Has_Removed_Null (Subp : Entity_Id) return Boolean is
      Called : constant Entity_Id := Called_Subprogram (Subp);
      F      : Entity_Id;
      P      : Entity_Id;

      function Removed (E1, E2 : Entity_Id) return Boolean is
        (Is_Optional_Type (Etype (E2))
          and then not Is_Optional_Type (Etype (E1))
          and then not Is_Inline_Optional
                         (Implementation_Base_Type (Etype (E1))));
      --  A type derived from a private type stays private where the full view
      --  of its parent is visible, and still includes null.

   begin
      if No (Called) then
         return False;

      elsif Ekind (Subp) = E_Function and then Removed (Subp, Called) then
         return True;
      end if;

      F := First_Formal (Subp);
      P := First_Formal (Called);
      while Present (F) and then Present (P) loop
         if Removed (F, P) then
            return True;
         end if;

         Next_Formal (F);
         Next_Formal (P);
      end loop;

      return False;
   end Has_Removed_Null;

   -------------------
   -- Has_Pin_Shape --
   -------------------

   function Has_Pin_Shape (D : Node_Id) return Boolean is
      P   : constant Node_Id := Prefix (D);
      Act : Node_Id;
      Tmp : Entity_Id;
   begin
      if Nkind (P) /= N_Expression_With_Actions
        or else not Is_Entity_Name (Expression (P))
        or else No (Entity (Expression (P)))
      then
         return False;
      end if;

      Tmp := Entity (Expression (P));
      Act := First (Actions (P));
      while Present (Act) loop
         if Nkind (Act) = N_Procedure_Call_Statement
           and then Is_Entity_Name (Name (Act))
           and then Is_RTE (Entity (Name (Act)), RE_Pin)
           and then Present (Parameter_Associations (Act))
           and then Nkind (First (Parameter_Associations (Act))) =
                      N_Attribute_Reference
           and then Nkind (Prefix (First (Parameter_Associations (Act)))) =
                      N_Explicit_Dereference
           and then Is_Entity_Name
                      (Prefix (Prefix (First (Parameter_Associations (Act)))))
           and then Entity
                      (Prefix (Prefix (First (Parameter_Associations (Act)))))
                    = Tmp
         then
            return True;
         end if;

         Next (Act);
      end loop;

      return False;
   end Has_Pin_Shape;

   -----------------------
   -- Has_Pinnable_Part --
   -----------------------

   function Has_Pinnable_Part
     (N   : Node_Id;
      Typ : Entity_Id;
      Lhs : Node_Id) return Boolean
   is
      Tgt : constant Name_Root := Root_Of (Lhs);

      function Is_Pinnable (Nod : Node_Id) return Traverse_Result;
      --  Abandon if Nod is the dereference of an optional object, or a
      --  subexpression of an optional wrapper type (other than N), which may
      --  be converted to the designated type when it is resolved, and the
      --  storage it designates may be owned by the target

      -----------------
      -- Is_Pinnable --
      -----------------

      function Is_Pinnable (Nod : Node_Id) return Traverse_Result is
         Src : Name_Root;

      begin
         if Is_Optional_Dereference (Nod)
           or else (Nod /= N
                     and then Nkind (Nod) in N_Subexpr
                     and then Present (Etype (Nod))
                     and then Is_Type (Etype (Nod))
                     and then Is_Optional_Wrapper (Etype (Nod)))
         then
            Src := Root_Of (Nod);

            if not Src.Fresh
              and then (No (Src.Obj)
                         or else No (Tgt.Obj)
                         or else Src.Obj = Tgt.Obj)
            then
               return Abandon;
            end if;
         end if;

         return OK;
      end Is_Pinnable;

      function Find_Pinnable is new Traverse_Func (Is_Pinnable);

   --  Start of processing for Has_Pinnable_Part

   begin
      if Find_Pinnable (N) = Abandon then
         return True;

      elsif Present (Etype (N))
        and then Is_Type (Etype (N))
        and then Is_Optional_Wrapper (Etype (N))
        and then Present (Typ)
        and then not Is_Optional_Wrapper (Typ)
      then
         declare
            Src : constant Name_Root := Root_Of (N);
         begin
            return not Src.Fresh
              and then (No (Src.Obj)
                         or else No (Tgt.Obj)
                         or else Src.Obj = Tgt.Obj);
         end;
      end if;

      return False;
   end Has_Pinnable_Part;

   ------------------------
   -- Has_User_Code_Call --
   ------------------------

   function Has_User_Code_Call (N : Node_Id) return Boolean is
      Found : Boolean := False;

      procedure Scan_List (L : List_Id);
      --  Scan the nodes of L

      function Visit (Nod : Node_Id) return Traverse_Result;
      --  Process one node

      procedure Scan is new Traverse_Proc (Visit);

      ---------------
      -- Scan_List --
      ---------------

      procedure Scan_List (L : List_Id) is
         Nod : Node_Id;
      begin
         if Present (L) then
            Nod := First (L);
            while Present (Nod) and then not Found loop
               Scan (Nod);
               Next (Nod);
            end loop;
         end if;
      end Scan_List;

      -----------
      -- Visit --
      -----------

      function Visit (Nod : Node_Id) return Traverse_Result is
      begin
         if Found then
            return Abandon;
         end if;

         Found := Is_User_Code_Node (Nod);

         case Nkind (Nod) is
            when N_And_Then
               | N_Or_Else
            =>
               Scan_List (Actions (Nod));

            when N_If_Expression =>
               Scan_List (Then_Actions (Nod));
               Scan_List (Else_Actions (Nod));

            when N_Case_Expression_Alternative =>
               Scan_List (Actions (Nod));

            when N_Elsif_Part
               | N_Iteration_Scheme
            =>
               Scan_List (Condition_Actions (Nod));

            when N_Package_Body
               | N_Package_Declaration
               | N_Protected_Body
               | N_Subprogram_Declaration
               | N_Task_Body
            =>
               return Skip;

            when others =>
               null;
         end case;

         if Found then
            return Abandon;
         else
            return OK;
         end if;
      end Visit;

   --  Start of processing for Has_User_Code_Call

   begin
      Scan (N);
      return Found;
   end Has_User_Code_Call;

   ----------------------
   -- Heap_Restriction --
   ----------------------

   function Heap_Restriction return String is
   begin
      if Restriction_Active (No_Finalization) then
         return "not allowed with restriction No_Finalization";

      elsif Restriction_Active (No_Allocators) then
         return "not allowed with restriction No_Allocators";

      elsif Restriction_Active (No_Implicit_Heap_Allocations) then
         return
           "not allowed with restriction No_Implicit_Heap_Allocations";

      elsif Restriction_Active (No_Standard_Storage_Pools) then
         return "not allowed with restriction No_Standard_Storage_Pools";

      elsif Present (Default_Pool) and then Nkind (Default_Pool) = N_Null then
         return
           "needs heap storage, not allowed with pragma "
           & "Default_Storage_Pool (null)";

      else
         return "";
      end if;
   end Heap_Restriction;

   ----------------------------
   -- Hoist_Optional_Indexes --
   ----------------------------

   procedure Hoist_Optional_Indexes (N : Node_Id) is
      Hoisted : Boolean := False;

      procedure Hoist (Expr : Node_Id);
      --  Evaluate Expr into a temporary if it may have side effects

      -----------
      -- Hoist --
      -----------

      procedure Hoist (Expr : Node_Id) is
      begin
         if Present (Expr)
           and then Nkind (Expr) in N_Subexpr
           and then not Side_Effect_Free (Expr)
         then
            Remove_Side_Effects (Expr);
            Hoisted := True;
         end if;
      end Hoist;

      --  Local variables

      Expr : Node_Id;

   --  Start of processing for Hoist_Optional_Indexes

   begin
      if not Expander_Active
        or else not Null_Inclusions_Used
        or else not (Has_Optional_Dereference (Prefix (N))
                      or else (Present (Etype (N))
                                and then Is_Optional_Wrapper (Etype (N))))
      then
         return;
      end if;

      if Nkind (N) = N_Indexed_Component then
         Expr := First (Expressions (N));
         while Present (Expr) loop
            Hoist (Expr);
            Next (Expr);
         end loop;

      --  The bounds of a slice are resolved (with the index type of the
      --  prefix, as in Sem_Res.Resolve_Slice) before the prefix, so that
      --  the actual subtype of the prefix is not built before they are
      --  evaluated.

      elsif Nkind (N) = N_Slice
        and then Nkind (Discrete_Range (N)) = N_Range
        and then not Is_Overloaded (Prefix (N))
        and then Is_Array_Type (Etype (Prefix (N)))
        and then
          (not Has_No_Side_Effects (Low_Bound (Discrete_Range (N)))
            or else not Has_No_Side_Effects (High_Bound (Discrete_Range (N))))
      then
         Resolve (Discrete_Range (N),
           Base_Type (Etype (First_Index (Etype (Prefix (N))))));
         Hoist (Low_Bound (Discrete_Range (N)));
         Hoist (High_Bound (Discrete_Range (N)));
      end if;

      if Hoisted then
         Recheck_Optional_Dereferences (Prefix (N));
      end if;
   end Hoist_Optional_Indexes;

   ---------------------
   -- In_Current_Unit --
   ---------------------

   function In_Current_Unit (Typ : Entity_Id; N : Node_Id) return Boolean is
      Typ_Unit : Unit_Number_Type;
      N_Unit   : Unit_Number_Type;
      CU       : Node_Id;

   begin
      if Sloc (Typ) <= Standard_Location
        or else From_Limited_With (Typ)
      then
         return False;
      end if;

      --  Get_Top_Level_Code_Unit maps subunits to their top-level unit and
      --  instances to the unit containing the instantiation.

      Typ_Unit := Get_Top_Level_Code_Unit (Typ);
      N_Unit   := Get_Top_Level_Code_Unit (N);

      if Typ_Unit = N_Unit then
         return True;
      end if;

      --  Otherwise Typ may be declared in the spec of the body containing N

      CU := Cunit (N_Unit);

      return Nkind (Unit (CU)) in N_Package_Body | N_Subprogram_Body
        and then Spec_Lib_Unit (CU) = Cunit (Typ_Unit);
   end In_Current_Unit;

   -------------------------
   -- In_Generic_Template --
   -------------------------

   function In_Generic_Template return Boolean is
   begin
      return Inside_A_Generic and then In_Template_Scope (Current_Scope);
   end In_Generic_Template;

   -------------------
   -- In_Early_Body --
   -------------------

   function In_Early_Body return Boolean is
      Subp : constant Entity_Id := Current_Subprogram;

   begin
      return Present (Subp)
        and then Is_Subprogram (Subp)
        and then (Is_Invariant_Procedure (Subp)
                   or else Is_TSS (Subp, TSS_Slice_Assign));
   end In_Early_Body;

   ----------------------------
   -- In_Ignored_Ghost_Scope --
   ----------------------------

   function In_Ignored_Ghost_Scope (E : Entity_Id) return Boolean is
      S : Entity_Id := Scope (E);

   begin
      while Present (S) and then S /= Standard_Standard loop
         if Is_Ignored_Ghost_Entity (S) then
            return True;
         end if;

         S := Scope (S);
      end loop;

      return False;
   end In_Ignored_Ghost_Scope;

   ---------------------------
   -- In_Predicate_Function --
   ---------------------------

   function In_Predicate_Function
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean
   is
      Func : constant Entity_Id := Predicate_Function (Typ);
      P    : Node_Id   := Parent (N);
      S    : Entity_Id := Current_Scope;

   begin
      if No (Func) then
         return False;
      end if;

      --  The expression of the aspect, and that of the pragma made for it, are
      --  also analyzed out of the function.

      while Present (P) and then Nkind (P) in N_Subexpr
                                            | N_Component_Association
                                            | N_Parameter_Association
                                            | N_Pragma_Argument_Association
      loop
         P := Parent (P);
      end loop;

      if (Nkind (P) = N_Aspect_Specification
           and then Entity (P) = Typ
           and then Get_Aspect_Id (P) in Aspect_Dynamic_Predicate
                                       | Aspect_Ghost_Predicate
                                       | Aspect_Predicate
                                       | Aspect_Static_Predicate)
        or else (Nkind (P) = N_Pragma
                  and then Pragma_Name (P) = Name_Predicate
                  and then Present (Corresponding_Aspect (P))
                  and then Entity (Corresponding_Aspect (P)) = Typ)
      then
         return True;
      end if;

      while Present (S) and then not Is_Subprogram (S) loop
         S := Scope (S);
      end loop;

      return Present (S) and then S = Func;
   end In_Predicate_Function;

   -----------------------
   -- In_Template_Scope --
   -----------------------

   function In_Template_Scope (S : Entity_Id) return Boolean is
      P : Entity_Id := S;

   begin
      while Present (P) and then P /= Standard_Standard loop
         if Is_Template_Unit (P) then
            return True;
         end if;

         P := Scope (P);
      end loop;

      return False;
   end In_Template_Scope;

   -------------------------
   -- Inheritance_Of_Null --
   -------------------------

   function Inheritance_Of_Null
     (Subp         : Entity_Id;
      Parent_Type  : Entity_Id;
      Derived_Type : Entity_Id) return Null_Inheritance
   is
      W : constant Entity_Id := First_Subtype_Wrapper (Parent_Type);

      Has_Null   : Boolean := False;
      Has_Plain  : Boolean := False;
      Removable  : Boolean := True;
      --  Subp has a formal or a result of type null or Parent_Type, and of
      --  type Parent_Type; all of the former can be replaced.

      procedure Examine (E : Entity_Id);
      --  Update the above for Subp or one of its formals

      -------------
      -- Examine --
      -------------

      procedure Examine (E : Entity_Id) is
         Acc : constant Boolean   :=
           Ekind (Etype (E)) = E_Anonymous_Access_Type;
         Typ : constant Entity_Id :=
           Base_Type (if Acc then Designated_Type (Etype (E)) else Etype (E));

      begin
         if Typ = W then
            Has_Null := True;

            if Acc
              or else (Is_Formal (E)
                        and then (Ekind (E) /= E_In_Parameter
                                   or else Present (Default_Value (E))))
            then
               Removable := False;
            end if;

         elsif Typ = Base_Type (Parent_Type) then
            Has_Plain := True;
         end if;
      end Examine;

      F : Entity_Id;

   --  Start of processing for Inheritance_Of_Null

   begin
      if No (W)
        or else Is_Tagged_Type (Derived_Type)
        or else not Is_Subprogram (Subp)
        or else not Is_Derived_From_Formal (Derived_Type)
      then
         return Regular;
      end if;

      if Ekind (Subp) = E_Function then
         Examine (Subp);
      end if;

      F := First_Formal (Subp);
      while Present (F) loop
         Examine (F);
         Next_Formal (F);
      end loop;

      if not Has_Null then
         return Regular;

      --  An operator would otherwise be replaced silently by the predefined
      --  one for operands of type Derived_Type.

      elsif Removable
        and then (not Has_Plain or else Chars (Subp) in Any_Operator_Name)
      then
         return Without_Null;

      else
         return (if Has_Plain then Regular else Not_Inherited);
      end if;
   end Inheritance_Of_Null;

   -----------------------
   -- Has_Others_Choice --
   -----------------------

   function Has_Others_Choice (N : Node_Id; Dims : Pos) return Boolean is
      Item : Node_Id;

   begin
      if Nkind (N) /= N_Aggregate then
         return False;
      end if;

      Item := First (Component_Associations (N));
      while Present (Item) loop
         if Nkind (Item) = N_Component_Association
           and then (Nkind (First (Choices (Item))) = N_Others_Choice
                      or else (Dims > 1
                                and then Has_Others_Choice
                                           (Expression (Item), Dims - 1)))
         then
            return True;
         end if;

         Next (Item);
      end loop;

      Item := First (Expressions (N));
      while Present (Item) loop
         if Dims > 1 and then Has_Others_Choice (Item, Dims - 1) then
            return True;
         end if;

         Next (Item);
      end loop;

      return False;
   end Has_Others_Choice;

   -------------------------
   -- Have_Value_Subtypes --
   -------------------------

   function Have_Value_Subtypes (T1, T2 : Entity_Id) return Boolean is
     (Is_Optional_Type (T1)
       and then Is_Inline_Optional (T1) = Is_Inline_Optional (T2)
       and then Is_Optional_Wrapper (T1) = Is_Optional_Wrapper (T2)
       and then (Is_Inline_Optional (T1)
                  or else Present (Optional_Scalar_Subtype (T1))
                  or else Present (Optional_Scalar_Subtype (T2))));

   -------------------------------
   -- Inherited_Optional_Formal --
   -------------------------------

   function Inherited_Optional_Formal (Formal : Entity_Id) return Entity_Id is
      Called : Entity_Id;
      F      : Entity_Id;
      P      : Entity_Id;

   begin
      if not Null_Inclusions_Used
        or else not Is_Type (Etype (Formal))
        or else not Is_Optional_Type (Etype (Formal))
      then
         return Empty;
      end if;

      Called := Called_Subprogram (Scope (Formal));

      if No (Called) then
         return Empty;
      end if;

      F := First_Formal (Scope (Formal));
      P := First_Formal (Called);
      while Present (F) and then F /= Formal loop
         Next_Formal (F);
         Next_Formal (P);
      end loop;

      if Present (F)
        and then Present (P)
        and then Is_Optional_Type (Etype (P))
        and then Base_Type (Etype (P)) /= Base_Type (Etype (Formal))
      then
         return P;
      else
         return Empty;
      end if;
   end Inherited_Optional_Formal;

   -------------------------------
   -- Inherited_Optional_Result --
   -------------------------------

   function Inherited_Optional_Result (Subp : Entity_Id) return Entity_Id is
      Called : constant Entity_Id := Called_Subprogram (Subp);

   begin
      if Present (Called)
        and then Ekind (Subp) = E_Function
        and then Is_Optional_Type (Etype (Subp))
        and then Is_Optional_Type (Etype (Called))
        and then Base_Type (Etype (Subp)) /= Base_Type (Etype (Called))
      then
         return Called;
      else
         return Empty;
      end if;
   end Inherited_Optional_Result;

   --------------------------------
   -- Instance_Parent_Subprogram --
   --------------------------------

   function Instance_Parent_Subprogram
     (Subp         : Entity_Id;
      Derived_Type : Entity_Id) return Entity_Id
   is
      Ancestor : Entity_Id;
      Op       : Entity_Id;
      W        : Entity_Id;

      function Uses (Op, W : Entity_Id) return Boolean;
      --  True if a formal or the result of Op is of the optional wrapper W, or
      --  of an anonymous access type designating it.

      ----------
      -- Uses --
      ----------

      function Uses (Op, W : Entity_Id) return Boolean is
         function Is_W (E : Entity_Id) return Boolean is
           (Is_Type (Etype (E))
             and then
               Base_Type
                 (if Ekind (Etype (E)) = E_Anonymous_Access_Type
                  then Designated_Type (Etype (E)) else Etype (E)) = W);

         F : Entity_Id := First_Formal (Op);

      begin
         while Present (F) loop
            if Is_W (F) then
               return True;
            end if;

            Next_Formal (F);
         end loop;

         return Is_W (Op);
      end Uses;

   --  Start of processing for Instance_Parent_Subprogram

   begin
      if not Null_Inclusions_Used then
         return Empty;
      end if;

      Ancestor := Formal_Ancestor (Derived_Type);

      if No (Ancestor) then
         return Empty;
      end if;

      W := First_Subtype_Wrapper (Ancestor);

      if No (W) or else Uses (Subp, W) then
         return Empty;
      end if;

      --  An overriding subprogram is not used: the subprograms of the formal
      --  type are those of its ancestor (RM 12.5.1(21)).

      Op := Subp;

      loop
         if Present (Alias (Op)) then
            Op := Alias (Op);
         elsif Present (Overridden_Operation (Op)) then
            Op := Overridden_Operation (Op);
         else
            return Empty;
         end if;

         if Uses (Op, W) then
            return Op;
         end if;
      end loop;
   end Instance_Parent_Subprogram;

   ----------------------------
   -- Insert_Boxed_Temporary --
   ----------------------------

   procedure Insert_Boxed_Temporary
     (N    : Node_Id;
      Obj  : Entity_Id;
      Subt : Entity_Id;
      Init : Node_Id)
   is
      Loc  : constant Source_Ptr := Sloc (N);
      Decl : constant Node_Id :=
        Make_Object_Declaration (Loc,
          Defining_Identifier => Obj,
          Object_Definition   => New_Occurrence_Of (Subt, Loc));
      Mark : constant Node_Id := Make_Null_Statement (Loc);

      Asn   : Node_Id;
      Owned : Node_Id := Empty;

   begin
      --  Mark tells where the actions of N are inserted

      Insert_Action (N, Mark);

      if Nkind (Parent (Mark)) in N_Case_Expression_Alternative
                                | N_Case_Statement_Alternative
                                | N_Elsif_Part
                                | N_If_Expression
                                | N_If_Statement
      then
         Insert_Action (Find_Master_Context (Mark), Decl);
         Set_Is_Safe_To_Reevaluate (Obj);

         --  A value owned by nothing, (_p => new T'(V)), is taken over after
         --  the release of the previous one: Obj._p := new T'(V).

         if Present (Init) and then Is_Optional_Aggregate (Init) then
            Owned := Expression (First (Component_Associations (Init)));
         end if;

         Asn :=
           Make_Assignment_Statement (Loc,
             Name       => New_Occurrence_Of (Obj, Loc),
             Expression =>
               (if Present (Init) and then No (Owned)
                then Init
                else Make_Null (Loc)));

         --  This null is not a value of N: no predicate applies to it

         Set_Suppress_Assignment_Checks
           (Asn, No (Init) or else Present (Owned));
         Insert_Action (N, Asn);

         if Present (Owned) then
            Asn :=
              Make_Assignment_Statement (Loc,
                Name       =>
                  Make_Component_Ref (New_Occurrence_Of (Obj, Loc)),
                Expression => Relocate_Node (Owned));
            Set_Assignment_OK (Name (Asn));
            Insert_Action (N, Asn);
         end if;

      else
         Set_Constant_Present (Decl, Present (Init));
         Set_Expression (Decl, Init);
         Insert_Action (N, Decl);
      end if;
   end Insert_Boxed_Temporary;

   ---------------------
   -- Insertion_Point --
   ---------------------

   function Insertion_Point (Context : Node_Id) return Node_Id is
      P : Node_Id := Context;

   begin
      while Present (P) loop
         case Nkind (P) is

            --  A declaration in a declarative list, but not one of a declare
            --  expression, which only contains object declarations.

            when N_Full_Type_Declaration
               | N_Object_Declaration
               | N_Subtype_Declaration
            =>
               if Is_List_Member (P)
                 and then Nkind (Parent (P)) /= N_Expression_With_Actions
               then
                  return P;
               else
                  return Empty;
               end if;

            --  Declarations that may contain a profile (parameters or result
            --  of subprograms, entries and access-to-subprogram types). The
            --  definition of a protected or task type, and the body of a
            --  protected type, cannot contain a type declaration: the
            --  wrapper is declared before the protected or task unit.

            when N_Abstract_Subprogram_Declaration
               | N_Entry_Body
               | N_Entry_Declaration
               | N_Expression_Function
               | N_Protected_Body
               | N_Protected_Type_Declaration
               | N_Single_Protected_Declaration
               | N_Single_Task_Declaration
               | N_Subprogram_Body
               | N_Subprogram_Body_Stub
               | N_Subprogram_Declaration
               | N_Subprogram_Renaming_Declaration
               | N_Task_Type_Declaration
            =>
               if Nkind (Parent (P)) = N_Protected_Body then
                  P := Parent (P);

               elsif Nkind (Parent (P)) in N_Protected_Definition
                                         | N_Task_Definition
               then
                  P := Parent (Parent (P));

               elsif Is_List_Member (P) then
                  return P;

               else
                  return Empty;
               end if;

            --  Parts of a type declaration or of a profile: look for the
            --  enclosing declaration.

            when N_Access_Definition
               | N_Access_Function_Definition
               | N_Access_Procedure_Definition
               | N_Component_Definition
               | N_Component_List
               | N_Constrained_Array_Definition
               | N_Derived_Type_Definition
               | N_Entry_Body_Formal_Part
               | N_Function_Specification
               | N_Parameter_Specification
               | N_Procedure_Specification
               | N_Record_Definition
               | N_Unconstrained_Array_Definition
               | N_Variant
               | N_Variant_Part
            =>
               P := Parent (P);

            --  Components of protected types are not supported (they would
            --  need the wrapper before the protected type declaration).

            when N_Component_Declaration =>
               if Nkind (Parent (P)) = N_Protected_Definition then
                  return Empty;
               end if;

               P := Parent (P);

            when others =>
               return Empty;
         end case;
      end loop;

      return Empty;
   end Insertion_Point;

   ----------------------
   -- Is_Ancestor_Node --
   ----------------------

   function Is_Ancestor_Node (A, N : Node_Id) return Boolean is
      P : Node_Id := N;
   begin
      while Present (P) loop
         if P = A then
            return True;
         end if;

         P := Parent (P);
      end loop;

      return False;
   end Is_Ancestor_Node;

   ------------------------
   -- Is_Captured_Source --
   ------------------------

   function Is_Captured_Source (E : Entity_Id; N : Node_Id) return Boolean is
      Blk  : Node_Id;
      Decl : constant Node_Id := Parent (E);

   begin
      if Ekind (E) /= E_Variable
        or else Comes_From_Source (E)
        or else not Is_Optional_Wrapper (Etype (E))
        or else Nkind (Decl) /= N_Object_Declaration
        or else not Is_List_Member (Decl)
        or else not Is_List_Member (N)
      then
         return False;
      end if;

      Blk := Parent (List_Containing (Decl));

      return Nkind (Blk) = N_Block_Statement
        and then Is_Rewrite_Substitution (Blk)
        and then Nkind (Original_Node (Blk)) = N_Assignment_Statement
        and then List_Containing (Decl) = Declarations (Blk)
        and then Present (Handled_Statement_Sequence (Blk))
        and then List_Containing (N) =
                   Statements (Handled_Statement_Sequence (Blk));
   end Is_Captured_Source;

   -----------------
   -- Is_Child_Of --
   -----------------

   function Is_Child_Of (Child, Par : Node_Id) return Boolean is
      Found : Boolean := False;

      function Visit (Nod : Node_Id) return Traverse_Result;
      --  Look for Child among the children of Par

      -----------
      -- Visit --
      -----------

      function Visit (Nod : Node_Id) return Traverse_Result is
      begin
         if Nod = Par then
            return OK;
         elsif Nod = Child then
            Found := True;
            return Abandon;
         else
            return Skip;
         end if;
      end Visit;

      procedure Search is new Traverse_Proc (Visit);

      L : List_Id;

   begin
      if No (Child) or else No (Par) or else Child = Par then
         return False;
      end if;

      if Is_List_Member (Child) then
         L := List_Containing (Child);

         if Parent (L) /= Par then
            return False;

         elsif (Nkind (Par) = N_If_Expression
                 and then L in Then_Actions (Par) | Else_Actions (Par))
           or else (Nkind (Par) in N_Elsif_Part | N_Iteration_Scheme
                     and then L = Condition_Actions (Par))
         then
            return True;
         end if;
      end if;

      Search (Par);
      return Found;
   end Is_Child_Of;

   --------------------------
   -- Invariant_Value_Type --
   --------------------------

   function Invariant_Value_Type (W : Entity_Id) return Entity_Id is
      T : constant Entity_Id := Base_Type (Optional_Value_Type (W));

   begin
      if Is_Incomplete_Type (T) and then Present (Full_View (T)) then
         return Base_Type (Full_View (T));
      else
         return T;
      end if;
   end Invariant_Value_Type;

   ---------------------------------
   -- Is_Component_Invariant_Type --
   ---------------------------------

   function Is_Component_Invariant_Type (Typ : Entity_Id) return Boolean is
   begin
      return Null_Inclusions_Used
        and then not Is_Frozen (Typ)
        and then not Has_Inherited_Invariants (Typ)
        and then No (Get_Pragma (Typ, Pragma_Invariant));
   end Is_Component_Invariant_Type;

   --------------------------
   -- Is_Convertible_Value --
   --------------------------

   function Is_Convertible_Value (T2, T1 : Entity_Id) return Boolean is
   begin
      return (Is_Numeric_Type (T2) and then Is_Numeric_Type (T1))
        or else Root_Type (Base_Type (T2)) = Root_Type (Base_Type (T1));
   end Is_Convertible_Value;

   -------------------------------
   -- Is_Converted_From_Subtype --
   -------------------------------

   function Is_Converted_From_Subtype
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean
   is
      Agg : Node_Id := N;
      Dcl : Node_Id;
      Val : Node_Id;

   begin
      --  R : constant A := <aggregate>'reference;  ...  R.all

      if Nkind (N) = N_Explicit_Dereference
        and then Is_Entity_Name (Prefix (N))
        and then Ekind (Entity (Prefix (N))) = E_Constant
        and then Is_Internal_Name (Chars (Entity (Prefix (N))))
      then
         Dcl := Parent (Entity (Prefix (N)));

         if Nkind (Dcl) = N_Object_Declaration
           and then Present (Expression (Dcl))
           and then Nkind (Expression (Dcl)) = N_Reference
         then
            Agg := Prefix (Expression (Dcl));
         end if;
      end if;

      if not Is_Optional_Aggregate (Agg)
        or else List_Length (Component_Associations (Agg)) /= 2
      then
         return False;
      end if;

      Val := Expression (Next (First (Component_Associations (Agg))));

      --  S'(V) may have been converted to the type of _v

      while Present (Val)
        and then Nkind (Val) = N_Type_Conversion
        and then Is_Scalar_Type (Etype (Val))
        and then Base_Type (Etype (Expression (Val))) =
                   Base_Type (Etype (Val))
        and then not Comes_From_Source (Val)
      loop
         Val := Expression (Val);
      end loop;

      --  The predicate of S has been evaluated for a conversion S (V) of the
      --  program, or that counts as such (see Convert_Scalar_Optional_Operand)

      if Present (Val)
        and then Nkind (Val) = N_Type_Conversion
        and then Comes_From_Source (Val)
      then
         return not Inside_Init_Proc
           and then Subtypes_Statically_Compatible
                      (Etype (Val), Optional_Scalar_Subtype (Typ));
      end if;

      --  S'(V) does not always evaluate the predicate: not in other generated
      --  subprograms, nor for a formal outside of the body (see
      --  Apply_Predicate_Check), nor for some default expressions in an
      --  initialization procedure, already analyzed without expansion. It
      --  must then be checked by the caller.

      return Present (Val)
        and then Nkind (Val) = N_Qualified_Expression
        and then not Inside_Init_Proc
        and then Predicate_Check_In_Scope (Expression (Val))
        and then not (Is_Entity_Name (Expression (Val))
                       and then Ekind (Entity (Expression (Val))) =
                                  E_In_Parameter)
        and then Subtypes_Statically_Compatible
                   (Etype (Val), Optional_Scalar_Subtype (Typ));
   end Is_Converted_From_Subtype;

   ---------------------
   -- Is_Fully_Frozen --
   ---------------------

   function Is_Fully_Frozen (Typ : Entity_Id) return Boolean is
      function Frozen (T : Entity_Id) return Boolean is
        (Is_Frozen (T)
          and then (No (Freeze_Node (T)) or else Analyzed (Freeze_Node (T))));
   begin
      --  The full view of a private type may be frozen first, within its
      --  package (by an expression function, for example): nothing freezes
      --  the type again for a wrapper created afterwards, which is recorded
      --  on the partial view only.

      if Is_Private_Type (Typ)
        and then Present (Full_View (Typ))
        and then Present (Freeze_Node (Full_View (Typ)))
        and then Analyzed (Freeze_Node (Full_View (Typ)))
      then
         return True;
      end if;

      return Frozen (Typ) and then Frozen (Base_Type (Typ));
   end Is_Fully_Frozen;

   -------------------------------
   -- Inline_Discriminant_Check --
   -------------------------------

   function Inline_Discriminant_Check (N : Node_Id) return Boolean is
      Loc      : constant Source_Ptr := Sloc (N);
      Comp_Typ : constant Entity_Id  := Etype (N);
      EWA      : Node_Id;
      New_Pref : Node_Id;
      Pref     : Node_Id;
      Ref_Type : Entity_Id;
      U        : Entity_Id;

   begin
      if not Pins_Enabled
        or else No (Comp_Typ)
        or else not Needs_Variant_Recheck (N)
      then
         return False;
      end if;

      U := Underlying_Type (Base_Type (Comp_Typ));

      if No (U)
        or else not (Is_Optional_Wrapper (U)
                      or else Has_Optional_Component (U))
      then
         return False;

      --  The pointer of an optional component (N._p): the check is made in
      --  the actions as usual, and again where the pointer is read if it is
      --  pinned (see Pin_Dereference). If the dereference is not pinned, no
      --  call that may execute user code comes between the check and the
      --  use of the pointer (see Verify_Pins).

      elsif Nkind (Parent (N)) = N_Selected_Component
        and then Prefix (Parent (N)) = N
        and then Chars (Selector_Name (Parent (N))) = Wrapper_Component_Name
      then
         return False;
      end if;

      --  A name that may have side effects is evaluated first (as by
      --  Generate_Discriminant_Check); the storage it denotes cannot be
      --  released while it is in use (its dereferences of optional objects
      --  are pinned), and it does not depend on a discriminant unless the
      --  name goes through the inline check of an enclosing component, in
      --  which case it is copied instead (see Is_Reevaluable): the verifier
      --  rejects the renaming of such a name before a call.

      --  The designated object of an optional object (X._p.all) is
      --  dereferenced again too (both dereferences are pinned if a call
      --  that may execute user code comes after them): the removal of the
      --  side effects of the dereference would capture the pointer before
      --  that call.

      Pref := Prefix (N);

      if Is_Reevaluable (Pref) then
         null;
      else
         Force_Evaluation (Pref, Name_Req => True);
         Pref := Prefix (N);
      end if;

      --  Generate:
      --    type Ann is access all Typ;
      --    ... (do
      --            [constraint_error when Check (Pref)
      --             "discriminant check failed"]
      --         in Pref'Reference).all.C

      Ref_Type := Make_Temporary (Loc, 'A');
      Insert_Action (N,
        Make_Full_Type_Declaration (Loc,
          Defining_Identifier => Ref_Type,
          Type_Definition     =>
            Make_Access_To_Object_Definition (Loc,
              All_Present        => True,
              Subtype_Indication =>
                New_Occurrence_Of (Etype (Pref), Loc))));

      EWA :=
        Make_Expression_With_Actions (Loc,
          Actions    => New_List (Make_Variant_Check (N)),
          Expression => Make_Null (Loc));
      New_Pref := Relocate_Node (Pref);
      Set_Expression (EWA, Make_Reference (Loc, New_Pref));

      Rewrite (Pref, Make_Explicit_Dereference (Loc, Prefix => EWA));
      Analyze_And_Resolve (EWA, Ref_Type, Suppress => All_Checks);
      Analyze_And_Resolve (Pref, Etype (New_Pref), Suppress => All_Checks);
      return True;
   end Inline_Discriminant_Check;

   ------------------------
   -- Inlining_Prevented --
   ------------------------

   function Inlining_Prevented (N : Node_Id) return Boolean is
      Found : Boolean := False;

      function Visit (Nod : Node_Id) return Traverse_Result;
      --  Set Found if Nod is the dereference of an optional object

      -----------
      -- Visit --
      -----------

      function Visit (Nod : Node_Id) return Traverse_Result is
      begin
         if Is_Optional_Dereference (Nod) then
            Found := True;
            return Abandon;
         end if;

         return OK;
      end Visit;

      procedure Search is new Traverse_Proc (Visit);

      --  Local variables

      A : Node_Id;

   --  Start of processing for Inlining_Prevented

   begin
      if not Pins_Enabled then
         return False;
      end if;

      A := First_Actual (N);
      while Present (A) and then not Found loop
         Search (A);
         Next_Actual (A);
      end loop;

      return Found;
   end Inlining_Prevented;

   ---------------------------------
   -- Insert_Owned_Release_Checks --
   ---------------------------------

   procedure Insert_Owned_Release_Checks (N : Node_Id) is
      Loc : constant Source_Ptr := Sloc (N);
      Lhs : constant Node_Id    := Name (N);

      function Checks (Typ : Entity_Id; Full_Ref : Node_Id) return List_Id;
      --  Return the checks of the blocks owned directly by Full_Ref, a name
      --  of type Typ (empty if there are none)

      ------------
      -- Checks --
      ------------

      function Checks (Typ : Entity_Id; Full_Ref : Node_Id) return List_Id is
         Result : constant List_Id   := New_List;
         U      : constant Entity_Id := Underlying_Type (Typ);
         Ref    : Node_Id            := Full_Ref;

         procedure Component_List_Checks (CL : Node_Id; Stmts : List_Id);
         --  Append to Stmts the checks of the components of record
         --  component list CL

         ---------------------------
         -- Component_List_Checks --
         ---------------------------

         procedure Component_List_Checks (CL : Node_Id; Stmts : List_Id) is
            Alts : List_Id;
            Item : Node_Id;
            Var  : Node_Id;
            Vrt  : Node_Id;

         begin
            Item := First_Non_Pragma (Component_Items (CL));
            while Present (Item) loop
               if Nkind (Item) = N_Component_Declaration then
                  Append_List_To (Stmts,
                    Checks
                      (Etype (Defining_Identifier (Item)),
                       Make_Selected_Component (Loc,
                         Prefix        => New_Copy_Tree (Ref),
                         Selector_Name =>
                           Make_Identifier (Loc,
                             Chars (Defining_Identifier (Item))))));
               end if;

               Next_Non_Pragma (Item);
            end loop;

            Vrt := Variant_Part (CL);

            if Present (Vrt) then
               Alts := New_List;
               Var  := First_Non_Pragma (Variants (Vrt));
               while Present (Var) loop
                  declare
                     Var_Stmts : constant List_Id := New_List;
                  begin
                     Component_List_Checks (Component_List (Var), Var_Stmts);

                     if Is_Empty_List (Var_Stmts) then
                        Append_To (Var_Stmts, Make_Null_Statement (Loc));
                     end if;

                     Append_To (Alts,
                       Make_Case_Statement_Alternative (Loc,
                         Discrete_Choices =>
                           New_Copy_List_Tree (Discrete_Choices (Var)),
                         Statements       => Var_Stmts));
                  end;

                  Next_Non_Pragma (Var);
               end loop;

               Append_To (Stmts,
                 Make_Case_Statement (Loc,
                   Expression   =>
                     Make_Selected_Component (Loc,
                       Prefix        => New_Copy_Tree (Ref),
                       Selector_Name =>
                         Make_Identifier (Loc, Chars (Name (Vrt)))),
                   Alternatives => Alts));
            end if;
         end Component_List_Checks;

         --  Local variables

         Decl : Node_Id;

      --  Start of processing for Checks

      begin
         --  The components are selected in the full view of a private type
         --  (the assignment may be outside its package)

         if Present (U) and then U /= Typ and then Is_Private_Type (Typ) then
            Ref := Unchecked_Convert_To (U, Ref);
         end if;

         if No (U) then
            null;

         elsif Is_Optional_Wrapper (U) then
            Append_To (Result,
              Make_Release_Check
                (Make_Selected_Component (Loc,
                   Prefix        => Ref,
                   Selector_Name =>
                     Make_Identifier (Loc, Wrapper_Component_Name))));

         elsif not Has_Optional_Component (Base_Type (U)) then
            null;

         elsif Is_Record_Type (U) then
            Decl := Parent (Base_Type (U));

            while Nkind (Decl) = N_Full_Type_Declaration
              and then Nkind (Type_Definition (Decl)) =
                         N_Derived_Type_Definition
              and then No (Record_Extension_Part (Type_Definition (Decl)))
            loop
               Decl :=
                 Parent (Base_Type (Etype (Defining_Identifier (Decl))));
            end loop;

            if Nkind (Decl) = N_Full_Type_Declaration
              and then Nkind (Type_Definition (Decl)) = N_Record_Definition
              and then Present (Component_List (Type_Definition (Decl)))
            then
               Component_List_Checks
                 (Component_List (Type_Definition (Decl)), Result);

            --  KNOWN GAP: other record types (tagged extensions) are not
            --  checked before the assignment; a pinned block is detached
            --  when the target is finalized.

            end if;

         --  Generate:
         --    for J1 in Ref'Range (1) loop ...
         --       <checks of Ref (J1, ...)>
         --    end loop;

         elsif Is_Array_Type (U) then
            declare
               Dims : constant Pos := Number_Dimensions (U);
               Idx  : array (1 .. Dims) of Name_Id;
               Elm  : constant Node_Id :=
                 Make_Indexed_Component (Loc,
                   Prefix      => New_Copy_Tree (Ref),
                   Expressions => New_List);
               Stmts : List_Id;

            begin
               for Dim in 1 .. Dims loop
                  Idx (Dim) := New_Internal_Name ('J');
                  Append_To (Expressions (Elm),
                    Make_Identifier (Loc, Idx (Dim)));
               end loop;

               Stmts := Checks (Component_Type (U), Elm);

               for Dim in reverse 1 .. Dims loop
                  Stmts := New_List (
                    Make_Loop_Statement (Loc,
                      Iteration_Scheme =>
                        Make_Iteration_Scheme (Loc,
                          Loop_Parameter_Specification =>
                            Make_Loop_Parameter_Specification (Loc,
                              Defining_Identifier         =>
                                Make_Defining_Identifier (Loc, Idx (Dim)),
                              Discrete_Subtype_Definition =>
                                Make_Attribute_Reference (Loc,
                                  Prefix         => New_Copy_Tree (Ref),
                                  Attribute_Name => Name_Range,
                                  Expressions    => New_List (
                                    Make_Integer_Literal (Loc, Dim))))),
                      Statements       => Stmts,
                      End_Label        => Empty));
               end loop;

               Append_List_To (Result, Stmts);
            end;
         end if;

         return Result;
      end Checks;

      --  Local variables

      Stmts : List_Id;

   --  Start of processing for Insert_Owned_Release_Checks

   begin
      if not Pins_Enabled then
         return;
      end if;

      --  The target is evaluated again by the checks

      Remove_Side_Effects (Lhs, Name_Req => True);

      Stmts := Checks (Etype (Lhs), Lhs);

      if Is_Non_Empty_List (Stmts) then
         Insert_Action (N,
           Make_If_Statement (Loc,
             Condition       =>
               Make_Op_Ne (Loc,
                 Left_Opnd  =>
                   New_Occurrence_Of (RTE (RE_Pins_In_Use), Loc),
                 Right_Opnd => Make_Integer_Literal (Loc, 0)),
             Then_Statements => Stmts),
           Suppress => All_Checks);
      end if;
   end Insert_Owned_Release_Checks;

   ----------------------------
   -- Is_Deferred_Derivation --
   ----------------------------

   function Is_Deferred_Derivation (Derived_Type : Entity_Id) return Boolean
   is
   begin
      for J in reverse 1 .. Derivations.Last loop
         if Derivations.Table (J).Derived_Type = Derived_Type
           or else (Is_Base_Type (Derived_Type)
                     and then Derivations.Table (J).Derived_Type =
                              First_Subtype (Derived_Type))
         then
            return Derivations.Table (J).Begun;
         end if;
      end loop;

      return False;
   end Is_Deferred_Derivation;

   ----------------------------
   -- Is_Derived_From_Formal --
   ----------------------------

   function Is_Derived_From_Formal (Typ : Entity_Id) return Boolean is
     (Null_Inclusions_Used
       and then (Is_Generic_Type (Typ)
                  or else (Nkind (Parent (Typ)) = N_Subtype_Declaration
                            and then
                              Present (Generic_Parent_Type (Parent (Typ))))
                  or else Present (Formal_Ancestor (Typ))));

   -----------------------------
   -- Is_Derived_From_Subtype --
   -----------------------------

   function Is_Derived_From_Subtype (D, S : Entity_Id) return Boolean is
      T   : Entity_Id := D;
      Def : Node_Id;
      Ind : Node_Id;

   begin
      loop
         if T = S then
            return True;
         end if;

         if Nkind (Original_Node (Parent (T))) = N_Subtype_Declaration then
            Ind := Subtype_Indication (Original_Node (Parent (T)));

         elsif Nkind (Original_Node (Parent (T))) = N_Full_Type_Declaration
           and then T = First_Subtype (T)
         then
            Def := Type_Definition (Original_Node (Parent (T)));

            if Nkind (Def) /= N_Derived_Type_Definition then
               return False;
            end if;

            Ind := Subtype_Indication (Def);

         else
            return False;
         end if;

         if Nkind (Ind) = N_Subtype_Indication then
            Ind := Subtype_Mark (Ind);
         end if;

         if not Is_Entity_Name (Ind) or else No (Entity (Ind)) then
            return False;
         end if;

         T := Entity (Ind);
      end loop;
   end Is_Derived_From_Subtype;

   -------------------------------
   -- Is_Distributed_Assignment --
   -------------------------------

   function Is_Distributed_Assignment (N : Node_Id) return Boolean is
      Stmt : Node_Id;

   begin
      if not Null_Inclusions_Used
        or else Nkind (N) /= N_Assignment_Statement
        or else not Is_List_Member (N)
      then
         return False;
      end if;

      --  N is in the statements of an if statement or of an alternative of
      --  a case statement that replaces an assignment statement.

      Stmt := Parent (N);

      if Nkind (Stmt) = N_Case_Statement_Alternative then
         Stmt := Parent (Stmt);
      end if;

      return Nkind (Stmt) in N_Case_Statement | N_If_Statement
        and then Is_Rewrite_Substitution (Stmt)
        and then Nkind (Original_Node (Stmt)) = N_Assignment_Statement
        and then Nkind (Expression (Original_Node (Stmt))) in
                   N_Case_Expression | N_If_Expression;
   end Is_Distributed_Assignment;

   -------------------
   -- Is_Fresh_Root --
   -------------------

   function Is_Fresh_Root (D : Node_Id) return Boolean is
      function Is_Call (Expr : Node_Id) return Boolean;
      --  True if Expr is a function call, possibly qualified or converted,
      --  or an aggregate

      -------------
      -- Is_Call --
      -------------

      function Is_Call (Expr : Node_Id) return Boolean is
         E : Node_Id := Expr;
      begin
         while Present (E)
           and then Nkind (E) in N_Qualified_Expression
                               | N_Type_Conversion
                               | N_Unchecked_Type_Conversion
         loop
            E := Expression (E);
         end loop;

         return Present (E)
           and then Nkind (E) in N_Aggregate | N_Function_Call;
      end Is_Call;

      --  Local variables

      P    : Node_Id := Prefix (D);
      E    : Entity_Id;
      Decl : Node_Id;

   --  Start of processing for Is_Fresh_Root

   begin
      loop
         --  The removal of side effects may have rewritten P._p as a
         --  reference to a constant Rnn := P._p

         if Is_Entity_Name (P)
           and then Ekind (Entity (P)) = E_Constant
           and then not Comes_From_Source (Entity (P))
           and then Nkind (Parent (Entity (P))) = N_Object_Declaration
           and then Present (Expression (Parent (Entity (P))))
           and then Is_Access_Type (Etype (P))
           and then Is_Optional_Wrapper_Access (Base_Type (Etype (P)))
         then
            P := Expression (Parent (Entity (P)));
         end if;

         case Nkind (P) is
            when N_Indexed_Component
               | N_Selected_Component
               | N_Slice
            =>
               P := Prefix (P);

            when N_Qualified_Expression
               | N_Type_Conversion
               | N_Unchecked_Type_Conversion
            =>
               P := Expression (P);

            when N_Expression_With_Actions =>
               P := Expression (P);

            when N_Function_Call =>
               return True;

            when N_Explicit_Dereference =>

               --  A function result designated by Rnn, with
               --    Rnn : constant <access> := F (...)'Reference;

               if Is_Entity_Name (Prefix (P))
                 and then not Comes_From_Source (Entity (Prefix (P)))
                 and then Ekind (Entity (Prefix (P))) = E_Constant
                 and then Nkind (Parent (Entity (Prefix (P)))) =
                            N_Object_Declaration
                 and then Present (Expression (Parent (Entity (Prefix (P)))))
                 and then Nkind (Expression (Parent (Entity (Prefix (P))))) =
                            N_Reference
               then
                  return
                    Is_Call
                      (Prefix (Expression (Parent (Entity (Prefix (P))))));

               --  The dereference of another optional object

               elsif Is_Pinnable_Dereference (P) then
                  P := Prefix (P);

               else
                  return False;
               end if;

            when N_Expanded_Name
               | N_Identifier
            =>
               E := Entity (P);

               if No (E) or else Ekind (E) not in E_Constant | E_Variable then
                  return False;
               end if;

               --  A constant of the wrapper type made by the compiler, like
               --  the copy of Apply_Boxed_Subtype_Check, owns its value until
               --  it is finalized, and no other code can name it. It may have
               --  been expanded as a renaming, of a function result usually.
               --  (There is no table of these copies, as New_Copy_Tree makes
               --  others.)

               if Ekind (E) = E_Variable
                 and then Is_Safe_To_Reevaluate (E)
                 and then Is_Optional_Wrapper (Etype (E))
               then
                  --  The same, declared outside of a branch

                  return True;

               elsif Ekind (E) = E_Constant
                 and then not Comes_From_Source (E)
                 and then Is_Optional_Wrapper (Etype (E))
               then
                  if No (Renamed_Object (E)) then
                     return Nkind (Parent (E)) = N_Object_Declaration
                       and then (Present (Expression (Parent (E)))
                                  or else No_Initialization (Parent (E)));
                  end if;

                  P := Renamed_Object (E);
                  goto Continue;

               elsif Present (Renamed_Object (E)) then
                  return False;
               end if;

               Decl := Parent (E);

               --  A constant of a declare expression owns its value (a copy,
               --  adjusted in its declaration), and no code outside the
               --  declare expression can name it: only its finalization, at
               --  the end of the declare expression, releases its blocks
               --  (review 7 d23, review 8 dx4)

               if Comes_From_Source (E) then
                  return Ekind (E) = E_Constant
                    and then Nkind (Decl) = N_Object_Declaration
                    and then Is_List_Member (Decl)
                    and then Nkind (Parent (Decl)) = N_Expression_With_Actions
                    and then List_Containing (Decl) = Actions (Parent (Decl))
                    and then Is_Ancestor_Node (Parent (Decl), D);
               end if;

               --  A temporary initialized by a function call, or in which an
               --  aggregate is built

               return Nkind (Decl) = N_Object_Declaration
                 and then (Is_Call (Expression (Decl))
                            or else Present (Last_Aggregate_Assignment (E)));

            when others =>
               return False;
         end case;

         <<Continue>>
      end loop;
   end Is_Fresh_Root;

   -------------------------
   -- Is_Inline_Candidate --
   -------------------------

   function Is_Inline_Candidate (Typ : Entity_Id) return Boolean is
      function OK (T : Entity_Id) return Boolean is
        (Is_Scalar_Type (T)
          and then not Is_Generic_Type (T)
          and then not Has_Private_Declaration (T)
          and then not Has_Private_Declaration (Root_Type (T))
          and then not Is_Private_Type (Root_Type (T)));
      --  True if T is a scalar type for every unit that can see it

   begin
      --  A subtype has the form of the first subtype, whose wrapper it shares

      return OK (Typ) and then OK (First_Subtype (Typ));
   end Is_Inline_Candidate;

   ---------------------
   -- Is_Inline_Check --
   ---------------------

   function Is_Inline_Check (N : Node_Id) return Boolean is
      Cond : Node_Id;

   begin
      if not Optional_Objects_Used
        or else Nkind (N) /= N_Raise_Constraint_Error
        or else No (Condition (N))
      then
         return False;
      end if;

      Cond := Original_Node (Condition (N));

      if Nkind (Cond) = N_Op_Not then
         Cond := Original_Node (Right_Opnd (Cond));
      end if;

      return Nkind (Cond) = N_Selected_Component
        and then Chars (Selector_Name (Cond)) = Name_Find ("_h");
   end Is_Inline_Check;

   ---------------------
   -- Is_Inline_Value --
   ---------------------

   function Is_Inline_Value (N : Node_Id) return Boolean is
   begin
      return Nkind (N) = N_Selected_Component
        and then Chars (Selector_Name (N)) = Name_Find ("_v")
        and then Present (Etype (Prefix (N)))
        and then Is_Inline_Optional (Base_Type (Etype (Prefix (N))));
   end Is_Inline_Value;

   ---------------------------------
   -- Is_Converted_Optional_Value --
   ---------------------------------

   function Is_Converted_Optional_Value (N : Node_Id) return Boolean is
     (Null_Inclusions_Used
       and then not Comes_From_Source (N)
       and then Nkind (Parent (N)) = N_Component_Association
       and then Is_Optional_Aggregate (Parent (Parent (N))));

   ---------------------------
   -- Is_Optional_Aggregate --
   ---------------------------

   function Is_Optional_Aggregate (N : Node_Id) return Boolean is
      Assoc : Node_Id;

      function Is_Choice (A : Node_Id; Name : Name_Id) return Boolean;
      --  True if association A has the single choice Name

      ---------------
      -- Is_Choice --
      ---------------

      function Is_Choice (A : Node_Id; Name : Name_Id) return Boolean is
      begin
         return Nkind (A) = N_Component_Association
           and then List_Length (Choices (A)) = 1
           and then Nkind (First (Choices (A))) = N_Identifier
           and then Chars (First (Choices (A))) = Name;
      end Is_Choice;

   begin
      if Nkind (N) /= N_Aggregate
        or else Present (Expressions (N))
        or else No (Component_Associations (N))
      then
         return False;
      end if;

      Assoc := First (Component_Associations (N));

      case List_Length (Component_Associations (N)) is
         when 1 =>
            return Is_Choice (Assoc, Wrapper_Component_Name);

         --  (_h => ..., _v => ...), see Resolve_Optional_Conversion

         when 2 =>
            return Is_Choice (Assoc, Name_Find ("_h"))
              and then Is_Choice (Next (Assoc), Name_Find ("_v"));

         when others =>
            return False;
      end case;
   end Is_Optional_Aggregate;

   -----------------------------
   -- Is_Optional_Dereference --
   -----------------------------

   function Is_Optional_Dereference (N : Node_Id) return Boolean is
   begin
      return Nkind (N) = N_Explicit_Dereference
        and then Nkind (Prefix (N)) = N_Selected_Component
        and then Chars (Selector_Name (Prefix (N))) = Wrapper_Component_Name
        and then Present (Etype (Prefix (Prefix (N))))
        and then Is_Optional_Wrapper (Etype (Prefix (Prefix (N))));
   end Is_Optional_Dereference;

   --------------------------------
   -- Is_Other_Composite_Subtype --
   --------------------------------

   function Is_Other_Composite_Subtype (Typ : Entity_Id) return Boolean is
     (Is_Composite_Type (Typ)
       and then not Is_Incomplete_Type (Typ)
       and then not Is_Class_Wide_Type (Typ)
       and then not Is_Optional_Type (Typ)
       and then First_Subtype (Typ) /= Typ);

   --------------------
   -- Is_Null_Actual --
   --------------------

   function Is_Null_Actual (N : Node_Id) return Boolean is
      Expr : Node_Id := N;

   begin
      loop
         Expr := Original_Node (Expr);

         exit when Nkind (Expr) not in N_Qualified_Expression
                                     | N_Type_Conversion;
         Expr := Expression (Expr);
      end loop;

      return Nkind (Expr) = N_Null;
   end Is_Null_Actual;

   --------------------------------
   -- Is_Optional_Image_Or_Value --
   --------------------------------

   function Is_Optional_Image_Or_Value (N : Node_Id) return Boolean is
      P : constant Node_Id := Prefix (N);

   begin
      return Null_Inclusions_Used
        and then Get_Attribute_Id (Attribute_Name (N)) in
                   Attribute_Image
                 | Attribute_Value
                 | Attribute_Wide_Image
                 | Attribute_Wide_Value
                 | Attribute_Wide_Wide_Image
                 | Attribute_Wide_Wide_Value
        and then Is_Entity_Name (P)
        and then Present (Entity (P))
        and then Is_Type (Entity (P))
        and then Is_Inline_Optional (Entity (P))
        and then Is_Scalar_Type (Optional_Value_Type (Entity (P)))
        and then not Has_Predicates (Entity (P))
        and then not Is_Generic_Actual_Type (Entity (P));
   end Is_Optional_Image_Or_Value;

   ------------------------------
   -- Is_Optional_Primitive_Of --
   ------------------------------

   function Is_Optional_Primitive_Of
     (T    : Entity_Id;
      E    : Entity_Id;
      Subp : Entity_Id) return Boolean
   is
      Typ : Entity_Id := Etype (E);

   begin
      if not Null_Inclusions_Used
        or else not (Comes_From_Source (Subp) or else Present (Alias (Subp)))
        or else not Is_Type (Typ)
      then
         return False;
      end if;

      if Ekind (Typ) = E_Anonymous_Access_Type then
         Typ := Designated_Type (Typ);
      end if;

      return Is_Optional_Type (Typ)
        and then Base_Type (Typ) = First_Subtype_Wrapper (T);
   end Is_Optional_Primitive_Of;

   ----------------------
   -- Is_Optional_Type --
   ----------------------

   function Is_Optional_Type (T : Entity_Id) return Boolean is
   begin
      return Is_Optional_Wrapper (T) or else Is_Inline_Optional (T);
   end Is_Optional_Type;

   -----------------------------------
   -- Is_Optional_Wrapper_Reference --
   -----------------------------------

   function Is_Optional_Wrapper_Reference (N : Node_Id) return Boolean is
   begin
      return Nkind (N) in N_Identifier | N_Expanded_Name
        and then not Comes_From_Source (N)
        and then Present (Entity (N))
        and then Is_Type (Entity (N))
        and then Is_Optional_Type (Entity (N));
   end Is_Optional_Wrapper_Reference;

   -------------------------
   -- Is_Out_Actual_Value --
   -------------------------

   function Is_Out_Actual_Value (N : Node_Id) return Boolean is
      P : Node_Id := N;

   begin
      while Nkind (Parent (P)) in N_Type_Conversion
                                | N_Unchecked_Type_Conversion
      loop
         P := Parent (P);
      end loop;

      return Is_Actual_Out_Or_In_Out_Parameter (P);
   end Is_Out_Actual_Value;

   ---------------------------
   -- Is_Part_Of_Out_Formal --
   ---------------------------

   function Is_Part_Of_Out_Formal (N : Node_Id) return Boolean is
      P : Node_Id := N;

   begin
      loop
         --  In the body of an entry, the formal has possibly been replaced by
         --  a component of the parameter block.

         if Is_Rewrite_Substitution (P)
           and then Is_Entity_Name (Original_Node (P))
           and then Present (Entity (Original_Node (P)))
           and then Ekind (Entity (Original_Node (P))) = E_Out_Parameter
         then
            return True;

         elsif Is_Entity_Name (P) then
            if No (Entity (P)) then
               return False;

            elsif Is_Object (Entity (P))
              and then Present (Renamed_Object (Entity (P)))
            then
               P := Renamed_Object (Entity (P));

            else
               return Ekind (Entity (P)) = E_Out_Parameter;
            end if;

         elsif Nkind (P) in N_Indexed_Component
                          | N_Selected_Component
                          | N_Slice
         then
            P := Prefix (P);

         elsif Nkind (P) in N_Qualified_Expression
                          | N_Type_Conversion
                          | N_Unchecked_Type_Conversion
         then
            P := Expression (P);

         else
            return False;
         end if;
      end loop;
   end Is_Part_Of_Out_Formal;

   -----------------------------------
   -- Is_Scalar_Optional_Conversion --
   -----------------------------------

   function Is_Scalar_Optional_Conversion
     (Target_Typ  : Entity_Id;
      Operand_Typ : Entity_Id) return Boolean
   is
   begin
      return Is_Inline_Optional (Target_Typ)
        and then Is_Inline_Optional (Operand_Typ)
        and then Base_Type (Target_Typ) /= Base_Type (Operand_Typ);
   end Is_Scalar_Optional_Conversion;

   ----------------------------------
   -- Is_Static_Optional_Aggregate --
   ----------------------------------

   function Is_Static_Optional_Aggregate (N : Node_Id) return Boolean is
      Assoc : Node_Id;
      Val   : Node_Id;

   begin
      --  (_h => True, _v => S'(V)), see Resolve_Optional_Conversion, or
      --  (_h => False, _v => <>), see Resolve_Optional_Null

      if not Is_Optional_Aggregate (N)
        or else List_Length (Component_Associations (N)) /= 2
      then
         return False;
      end if;

      Assoc := Next (First (Component_Associations (N)));
      Val   := Expression (Assoc);

      --  S'(V) is not static if S has a dynamic predicate. The qualification
      --  is not in the source: what counts is V, as for a component of type S.

      if Present (Val)
        and then Nkind (Val) = N_Qualified_Expression
        and then not Comes_From_Source (Val)
        and then not Raises_Constraint_Error (Val)
        and then Is_OK_Static_Expression (Expression (Val))
      then
         return True;
      end if;

      return Box_Present (Assoc)
        or else (Present (Val) and then Is_OK_Static_Expression (Val));
   end Is_Static_Optional_Aggregate;

   ------------------------
   -- Is_Value_Attribute --
   ------------------------

   function Is_Value_Attribute (Attr : Attribute_Id) return Boolean is
        (Attr in Attribute_Adjacent
               | Attribute_Aft
               | Attribute_Base
               | Attribute_Ceiling
               | Attribute_Compose
               | Attribute_Copy_Sign
               | Attribute_Delta
               | Attribute_Denorm
               | Attribute_Digits
               | Attribute_Emax
               | Attribute_Enum_Rep
               | Attribute_Enum_Val
               | Attribute_Epsilon
               | Attribute_Exponent
               | Attribute_First
               | Attribute_First_Valid
               | Attribute_Fixed_Value
               | Attribute_Floor
               | Attribute_Fore
               | Attribute_Fraction
               | Attribute_Image
               | Attribute_Integer_Value
               | Attribute_Large
               | Attribute_Last
               | Attribute_Last_Valid
               | Attribute_Leading_Part
               | Attribute_Machine
               | Attribute_Machine_Emax
               | Attribute_Machine_Emin
               | Attribute_Machine_Mantissa
               | Attribute_Machine_Overflows
               | Attribute_Machine_Radix
               | Attribute_Machine_Rounding
               | Attribute_Machine_Rounds
               | Attribute_Mantissa
               | Attribute_Max
               | Attribute_Min
               | Attribute_Mod
               | Attribute_Model
               | Attribute_Model_Emin
               | Attribute_Model_Epsilon
               | Attribute_Model_Mantissa
               | Attribute_Model_Small
               | Attribute_Modulus
               | Attribute_Pos
               | Attribute_Pred
               | Attribute_Range
               | Attribute_Range_Length
               | Attribute_Remainder
               | Attribute_Round
               | Attribute_Rounding
               | Attribute_Safe_Emax
               | Attribute_Safe_First
               | Attribute_Safe_Large
               | Attribute_Safe_Last
               | Attribute_Safe_Small
               | Attribute_Scale
               | Attribute_Scaling
               | Attribute_Signed_Zeros
               | Attribute_Small
               | Attribute_Small_Denominator
               | Attribute_Small_Numerator
               | Attribute_Succ
               | Attribute_Truncation
               | Attribute_Unbiased_Rounding
               | Attribute_Val
               | Attribute_Value
               | Attribute_Wide_Image
               | Attribute_Wide_Value
               | Attribute_Wide_Wide_Image
               | Attribute_Wide_Wide_Value
               | Attribute_Wide_Wide_Width
               | Attribute_Wide_Width
               | Attribute_Width);

   --------------------------
   -- Is_Volatile_Optional --
   --------------------------

   function Is_Volatile_Optional (Opt : Node_Id) return Boolean is
   begin
      return Present (Etype (Opt))
        and then Is_Inline_Optional (Base_Type (Etype (Opt)))
        and then (Is_Volatile_Object_Ref (Opt)
                   or else (Is_Entity_Name (Opt)
                             and then Is_Object (Entity (Opt))
                             and then Treat_As_Volatile (Entity (Opt))));
   end Is_Volatile_Optional;

   ----------------------------------
   -- Is_Inline_Discriminant_Check --
   ----------------------------------

   function Is_Inline_Discriminant_Check (N : Node_Id) return Boolean is
      A : Node_Id;
   begin
      if Nkind (N) /= N_Expression_With_Actions
        or else Nkind (Expression (N)) /= N_Reference
        or else List_Length (Actions (N)) /= 1
      then
         return False;
      end if;

      A := First (Actions (N));
      return Nkind (A) = N_Raise_Constraint_Error
        and then Reason (A) =
                   UI_From_Int (RT_Exception_Code'Pos
                                  (CE_Discriminant_Check_Failed));
   end Is_Inline_Discriminant_Check;

   ------------------------
   -- Is_Known_Safe_Type --
   ------------------------

   function Is_Known_Safe_Type (T : Entity_Id) return Boolean is
      Typ : constant Entity_Id := Base_Type (T);
   begin
      if Is_Class_Wide_Type (Typ) or else not In_Internal_Unit (Typ) then
         return False;
      end if;

      Get_Name_String (Unit_Name (Get_Source_Unit (Typ)));

      return Name_Buffer (1 .. Name_Len) in
               "ada.strings.unbounded%s"
             | "ada.strings.wide_unbounded%s"
             | "ada.strings.wide_wide_unbounded%s"
             | "ada.strings.wide_maps%s"
             | "ada.strings.wide_wide_maps%s"
             | "ada.numerics.big_numbers.big_integers%s"
             | "ada.numerics.big_numbers.big_reals%s";
   end Is_Known_Safe_Type;

   -------------------
   -- Is_Inert_Type --
   -------------------

   function Is_Inert_Type (T : Entity_Id) return Boolean is
      Visited : Elist_Id := No_Elist;
      --  The types being checked (recursive types)

      function Has_User_Attribute (U : Entity_Id) return Boolean;
      --  True if U has a user-specified Put_Image or stream attribute

      function Inert (Typ : Entity_Id) return Boolean;
      --  Process one type

      ------------------------
      -- Has_User_Attribute --
      ------------------------

      function Has_User_Attribute (U : Entity_Id) return Boolean is
      begin
         return Present (Find_Aspect (U, Aspect_Put_Image))
           or else Present (Find_Aspect (U, Aspect_Read))
           or else Present (Find_Aspect (U, Aspect_Write))
           or else Present (Find_Aspect (U, Aspect_Input))
           or else Present (Find_Aspect (U, Aspect_Output))
           or else Present (Get_Rep_Item (U, Name_Put_Image))
           or else Present (Get_Rep_Item (U, Name_Read))
           or else Present (Get_Rep_Item (U, Name_Write))
           or else Present (Get_Rep_Item (U, Name_Input))
           or else Present (Get_Rep_Item (U, Name_Output));
      end Has_User_Attribute;

      -----------
      -- Inert --
      -----------

      function Inert (Typ : Entity_Id) return Boolean is
         Comp : Entity_Id;
         Decl : Node_Id;
         U    : Entity_Id;

      begin
         if No (Typ) or else Has_Predicates (Typ) then
            return False;

         --  The equality of a private type is its primitive equality (see
         --  Make_Wrapper_Bodies), which may be declared for the partial view

         elsif Is_Private_Type (Typ)
           and then not Is_Known_Safe_Type (Typ)
           and then Present (Get_User_Defined_Equality (Base_Type (Typ)))
           and then not Is_Safe_Run_Time_Entity
                          (Get_User_Defined_Equality (Base_Type (Typ)))
         then
            return False;
         end if;

         U := Underlying_Type (Typ);

         if No (U) then
            return False;

         elsif Has_Predicates (U)
           or else Has_Invariants (U)
           or else Has_DIC (U)
           or else Has_User_Attribute (U)
           or else Has_User_Attribute (Base_Type (U))
         then
            return False;

         elsif Is_Access_Type (U) then
            return not Is_Access_Subprogram_Type (U)
              and then
                (No (Associated_Storage_Pool (Root_Type (U)))
                  or else In_Internal_Unit
                            (Associated_Storage_Pool (Root_Type (U))));

         elsif Is_Elementary_Type (U) then
            return True;

         elsif Is_Known_Safe_Type (Typ) or else Is_Known_Safe_Type (U) then
            return True;

         elsif Is_Class_Wide_Type (U)
           or else Is_Tagged_Type (U)
           or else Is_Interface (U)
           or else Is_Concurrent_Type (U)
           or else Has_Task (U)
           or else Needs_Finalization (U)
         then
            return False;

         elsif Present (Visited) and then Contains (Visited, Base_Type (U))
         then
            return True;
         end if;

         Append_New_Elmt (Base_Type (U), Visited);

         if Is_Record_Type (U)
           and then Present (Get_User_Defined_Equality (Base_Type (U)))
         then
            return False;

         elsif Is_Array_Type (U) then
            return Inert (Component_Type (U));

         elsif Is_Record_Type (U) then
            Comp := First_Component_Or_Discriminant (Base_Type (U));
            while Present (Comp) loop
               if not Inert (Etype (Comp)) then
                  return False;
               end if;

               --  A default expression with a call that may execute user
               --  code (made by the initialization procedure)

               Decl := Parent (Comp);

               if Nkind (Decl) in N_Component_Declaration
                                | N_Discriminant_Specification
                 and then Present (Expression (Decl))
                 and then Has_User_Code_Call (Expression (Decl))
               then
                  return False;
               end if;

               Next_Component_Or_Discriminant (Comp);
            end loop;

            return True;
         end if;

         return False;
      end Inert;

   --  Start of processing for Is_Inert_Type

   begin
      return Inert (T);
   end Is_Inert_Type;

   -----------------------
   -- Is_Passed_By_Copy --
   -----------------------

   function Is_Passed_By_Copy (F : Entity_Id) return Boolean is
      Subp : constant Entity_Id := Scope (F);
      T    : constant Entity_Id := Underlying_Type (Etype (F));
   begin
      return Ekind (F) = E_In_Parameter
        and then Present (T)
        and then Is_Elementary_Type (T)
        and then not Is_Aliased (F)
        and then Mechanism (F) in Default_Mechanism | By_Copy
        and then not Is_By_Reference_Type (T)
        and then Present (Subp)
        and then Convention (Subp) in Convention_Ada
                                    | Convention_Intrinsic
                                    | Convention_Entry
                                    | Convention_Protected
                                    | Convention_Stubbed
                                    | Convention_Ada_Pass_By_Copy
                                    | Convention_C_Family
                                    | Convention_Stdcall
        and then Known_Esize (T)
        and then Esize (T) <= 2 * System_Address_Size;
   end Is_Passed_By_Copy;

   -----------------------------
   -- Is_Pinnable_Dereference --
   -----------------------------

   function Is_Pinnable_Dereference (N : Node_Id) return Boolean is
      Ptr : Entity_Id;

   begin
      if Nkind (N) /= N_Explicit_Dereference
        or else No (Etype (Prefix (N)))
      then
         return False;
      end if;

      Ptr := Base_Type (Etype (Prefix (N)));

      if not Is_Access_Type (Ptr)
        or else not Is_Optional_Wrapper_Access (Ptr)
        or else No (Optional_Wrapper_Release (Ptr))
      then
         return False;

      --  The address of a block computed for the pin table is not a
      --  reference that lives across a call

      elsif Nkind (Parent (N)) = N_Attribute_Reference
        and then Attribute_Name (Parent (N)) = Name_Address
      then
         return False;

      --  A block being initialized by an implicit allocation is owned by no
      --  object yet (P := new T; P.all := V;)

      elsif Is_Entity_Name (Prefix (N))
        and then Ekind (Entity (Prefix (N))) in E_Constant | E_Variable
        and then not Comes_From_Source (Entity (Prefix (N)))
        and then Nkind (Parent (Entity (Prefix (N)))) = N_Object_Declaration
        and then Present (Expression (Parent (Entity (Prefix (N)))))
        and then Nkind (Expression (Parent (Entity (Prefix (N))))) =
                   N_Allocator
      then
         return False;
      end if;

      return True;
   end Is_Pinnable_Dereference;

   ----------------------
   -- Is_Read_By_Value --
   ----------------------

   function Is_Read_By_Value (D : Node_Id; Call : Node_Id) return Boolean is
      P    : Node_Id := D;
      Par  : Node_Id;
      Act  : Node_Id;
      A    : Node_Id;
      Form : Entity_Id;
      T    : Entity_Id;
      Elem : Boolean := False;

   begin
      if Nkind (Call) not in N_Entry_Call_Statement
                           | N_Function_Call
                           | N_Procedure_Call_Statement
        or else not Is_Entity_Name (Name (Call))
        or else No (Entity (Name (Call)))
        or else not Is_Overloadable (Entity (Name (Call)))
      then
         return False;
      end if;

      --  Go up from D to an actual of Call, through subexpressions that are
      --  of an elementary type from the first one (other than the access
      --  types of the optional wrappers, so that the dereferences of a name
      --  are all pinned or none is) and are used for their value.

      loop
         T := Etype (P);

         if Present (T)
           and then Is_Type (T)
           and then Is_Elementary_Type (T)
           and then not (Is_Access_Type (T)
                          and then Is_Optional_Wrapper_Access (Base_Type (T)))
         then
            Elem := True;

         elsif Elem then
            return False;
         end if;

         Par := Parent (P);
         Act := P;

         if Nkind (Par) = N_Parameter_Association then
            Act := Par;
            Par := Parent (Par);
         end if;

         exit when Par = Call;

         --  An action of an expression (a check, or the declaration of a
         --  constant, made for the evaluation of the expression): go on from
         --  the expression

         if (Nkind (Par) in N_Raise_xxx_Error
              or else (Nkind (Par) = N_Object_Declaration
                        and then Constant_Present (Par)))
           and then Is_List_Member (Par)
           and then Nkind (Parent (Par)) in N_And_Then
                                          | N_Case_Expression_Alternative
                                          | N_Expression_With_Actions
                                          | N_If_Expression
                                          | N_Or_Else
         then
            Par := Parent (Par);

            if Nkind (Par) = N_Case_Expression_Alternative then
               Par := Parent (Par);
            end if;

            Elem := False;
            P    := Par;
            goto Continue;
         end if;

         if No (Par)
           or else Nkind (Par) not in N_Subexpr
           or else (Nkind (Par) = N_Attribute_Reference
                     and then P = Prefix (Par)
                     and then Get_Attribute_Id (Attribute_Name (Par)) in
                                Attribute_Access
                              | Attribute_Address
                              | Attribute_Unchecked_Access
                              | Attribute_Unrestricted_Access)
         then
            return False;
         end if;

         P := Par;

         <<Continue>>
      end loop;

      --  P is an actual of Call (or its name): the formal must be of mode in
      --  and passed by copy (P is of an elementary type)

      if not Elem or else P = Name (Call) then
         return False;
      end if;

      A    := First_Actual (Call);
      Form := First_Formal (Entity (Name (Call)));
      while Present (A) and then Present (Form) loop
         if A = P or else Parent (A) = Act then
            return Is_Passed_By_Copy (Form);
         end if;

         Next_Actual (A);
         Next_Formal (Form);
      end loop;

      return False;
   end Is_Read_By_Value;

   --------------------
   -- Is_Reevaluable --
   --------------------

   function Is_Reevaluable (E : Node_Id) return Boolean is
      X : Node_Id;
   begin
      case Nkind (E) is
         when N_Expanded_Name
            | N_Identifier
         =>
            return Present (Entity (E))
              and then Is_Object (Entity (E))
              and then not Treat_As_Volatile (Entity (E));

         when N_Selected_Component =>
            return Present (Etype (E))
              and then not Treat_As_Volatile (Etype (E))
              and then Is_Reevaluable (Prefix (E));

         when N_Indexed_Component =>
            X := First (Expressions (E));
            while Present (X) loop
               if not Compile_Time_Known_Value (X) then
                  return False;
               end if;

               Next (X);
            end loop;

            return Is_Reevaluable (Prefix (E));

         --  The inline check of a discriminant-dependent component, the
         --  designated object of an optional object or of a constant made
         --  by the compiler to hold a pointer (whose block is pinned if a
         --  call that may execute user code follows, see Verify_Pins)

         when N_Explicit_Dereference =>
            return Is_Inline_Discriminant_Check (Prefix (E))
              or else (Is_Optional_Dereference (E)
                        and then Is_Reevaluable (Prefix (Prefix (E))))
              or else (Is_Entity_Name (Prefix (E))
                        and then Present (Entity (Prefix (E)))
                        and then Ekind (Entity (Prefix (E))) = E_Constant
                        and then not Comes_From_Source (Entity (Prefix (E))));

         when others =>
            return False;
      end case;
   end Is_Reevaluable;

   ---------------------
   -- Is_Risky_Actual --
   ---------------------

   function Is_Risky_Actual (A : Node_Id; F : Entity_Id) return Boolean is
   begin
      --  The value of an optional object passed for a formal of the
      --  designated type (converted when the actual is resolved), or a
      --  name that goes through the dereference of an optional object.

      if Present (Etype (A))
        and then Is_Optional_Wrapper (Etype (A))
        and then not Is_Optional_Wrapper (Etype (F))
      then
         return True;
      end if;

      return Has_Optional_Dereference (A) and then not Is_Passed_By_Copy (F);
   end Is_Risky_Actual;

   -----------------------------
   -- Is_Safe_Run_Time_Entity --
   -----------------------------

   function Is_Safe_Run_Time_Entity (E : Entity_Id) return Boolean is

      --  A call to the run-time library (the predefined and GNAT units) is
      --  treated as possibly executing user code, unless it is known not
      --  to: the units that can call user code that was registered or
      --  supplied by the program are excluded, and so are the subprograms
      --  through which user code can be passed or reached:

      --    * a formal (or result) of an access-to-subprogram type, named or
      --      anonymous (Ada.Strings.Fixed.Translate with a mapping function,
      --      Ada.Directories.Search, GNAT.Heap_Sort...);

      --    * a formal (or result) of a tagged, class-wide, interface, task
      --      or protected type, or of a type with a part of such a type or
      --      of a private type whose full view is not known, unless the type
      --      is one of the language-defined types whose operations execute
      --      no user code (Unbounded_String...): the subprogram may dispatch
      --      to user code, including by redispatching on a view conversion;
      --      a type with controlled parts declared by the library is tagged
      --      and is excluded too, unless it is one of these types;

      --    * a subprogram of an instance made outside the library of a
      --      generic unit of the library, if the generic has a formal
      --      subprogram or a formal package, or if an actual type or the
      --      type of a formal object is not inert (see Is_Inert_Type):
      --      Ada.Containers, GNAT.Heap_Sort_G, Enumeration_IO of a type with
      --      a user-defined Put_Image, GNAT.Table or GNAT.Dynamic_Tables with
      --      a component that has a controlled or optional part or a default
      --      expression that calls user code...

      --  Intrinsic subprograms (operators, shifts, conversions...) execute
      --  no user code. The objects of System.Soft_Links that the expanded
      --  code calls are known; another soft link may be set by the program
      --  and is excluded.

      Visited : Elist_Id := No_Elist;
      --  The types being checked by Type_Is_Safe (recursive types)

      function Unit_Of (Ent : Entity_Id) return String;
      --  The name of the unit that declares Ent, in lower case

      function Starts (Nam : String; Pref : String) return Boolean is
        (Nam'Length >= Pref'Length
          and then Nam (Nam'First .. Nam'First + Pref'Length - 1) = Pref);

      function In_Unsafe_Unit (Ent : Entity_Id) return Boolean;
      --  True if Ent is declared in a unit that can call user code that was
      --  registered or supplied by the program, or that lets other tasks
      --  run user code synchronized with the current task

      function Type_Is_Safe (T : Entity_Id) return Boolean;
      --  True if a formal or result of type T cannot be used to reach user
      --  code (see above)

      function Instance_Is_Safe (Inst : Entity_Id) return Boolean;
      --  Inst is an instance made outside the library: True if the generic
      --  has neither formal subprograms nor formal packages, and every
      --  actual type, and the type of every formal object, is inert (see
      --  Is_Inert_Type): the code of the instance may then neither execute
      --  user code nor release the value of an optional object (the
      --  operations it applies to the values of the actual types, which
      --  may be those of an object of the program, as in a table that
      --  holds optional components, would do that otherwise)

      function Subprogram_Is_Safe (Subp : Entity_Id) return Boolean;
      --  True if no formal or result of Subp is of an unsafe type

      function Made_By_Program (Inst : Entity_Id) return Boolean;
      --  Inst is an instance: True if it, or an enclosing instance, is made
      --  outside the library. (The source location of an entity of an
      --  instance is in the template, so In_Internal_Unit is True for it:
      --  the locations of the instantiations are checked instead.)

      ---------------------
      -- Made_By_Program --
      ---------------------

      function Made_By_Program (Inst : Entity_Id) return Boolean is
         Loc : Source_Ptr := Sloc (Inst);
      begin
         loop
            if not In_Internal_Unit (Loc) then
               return True;
            end if;

            Loc := Instantiation_Location (Loc);
            exit when Loc = No_Location;
         end loop;

         return False;
      end Made_By_Program;

      -------------
      -- Unit_Of --
      -------------

      function Unit_Of (Ent : Entity_Id) return String is
      begin
         Get_Name_String (Unit_Name (Get_Source_Unit (Ent)));
         return Name_Buffer (1 .. Name_Len);
      end Unit_Of;

      --------------------
      -- In_Unsafe_Unit --
      --------------------

      function In_Unsafe_Unit (Ent : Entity_Id) return Boolean is
         Nam : constant String := Unit_Of (Ent);
      begin
         return Starts (Nam, "ada.asynchronous_task_control")
           or else Starts (Nam, "ada.calendar.delays")
           or else Starts (Nam, "ada.dispatching")
           or else Starts (Nam, "ada.dynamic_priorities")
           or else Starts (Nam, "ada.execution_time")
           or else Starts (Nam, "ada.finalization")
           or else Starts (Nam, "ada.interrupts")
           or else Starts (Nam, "ada.real_time.delays")
           or else Starts (Nam, "ada.real_time.timing_events")
           or else Starts (Nam, "ada.streams")
           or else Starts (Nam, "ada.strings.text_buffers")
           or else Starts (Nam, "ada.synchronous_barriers")
           or else Starts (Nam, "ada.synchronous_task_control")
           or else Starts (Nam, "ada.task_attributes")
           or else Starts (Nam, "ada.task_identification")
           or else Starts (Nam, "ada.task_termination")
           or else Starts (Nam, "gnat.exception_actions")
           or else Starts (Nam, "gnat.threads")
           or else Starts (Nam, "system.finalization")
           or else Starts (Nam, "system.interrupts")
           or else Starts (Nam, "system.partition_interface")
           or else Starts (Nam, "system.put_images")
           or else Starts (Nam, "system.rpc")
           or else Starts (Nam, "system.storage_pools")
           or else Starts (Nam, "system.stream_attributes")
           or else Starts (Nam, "system.strings.stream_ops")
           or else Starts (Nam, "system.task_primitives")
           or else Starts (Nam, "system.tasking");
      end In_Unsafe_Unit;

      ------------------
      -- Type_Is_Safe --
      ------------------

      function Type_Is_Safe (T : Entity_Id) return Boolean is
         Comp : Entity_Id;
         U    : Entity_Id;

      begin
         if No (T) then
            return False;
         end if;

         U := Underlying_Type (T);

         if No (U) then
            return False;

         elsif Is_Access_Type (U) then
            return not Is_Access_Subprogram_Type (U);

         elsif Is_Elementary_Type (U) then
            return True;

         elsif Is_Known_Safe_Type (T) or else Is_Known_Safe_Type (U) then
            return True;

         elsif Is_Class_Wide_Type (U)
           or else Is_Tagged_Type (U)
           or else Is_Interface (U)
           or else Is_Concurrent_Type (U)
         then
            return False;

         elsif Present (Visited) and then Contains (Visited, Base_Type (U))
         then
            return True;
         end if;

         Append_New_Elmt (Base_Type (U), Visited);

         if Is_Array_Type (U) then
            return Type_Is_Safe (Component_Type (U));

         elsif Is_Record_Type (U) then
            Comp := First_Component_Or_Discriminant (U);
            while Present (Comp) loop
               if not Type_Is_Safe (Etype (Comp)) then
                  return False;
               end if;

               Next_Component_Or_Discriminant (Comp);
            end loop;

            return True;
         end if;

         return False;
      end Type_Is_Safe;

      ----------------------
      -- Instance_Is_Safe --
      ----------------------

      function Instance_Is_Safe (Inst : Entity_Id) return Boolean is
         Holder : Entity_Id := Inst;
         Ent    : Entity_Id;

      begin
         --  The actuals of the instance of a generic subprogram are declared
         --  in its wrapper package

         if Ekind (Inst) in E_Function | E_Procedure
           and then Present (Scope (Inst))
           and then Ekind (Scope (Inst)) = E_Package
           and then Is_Wrapper_Package (Scope (Inst))
         then
            Holder := Scope (Inst);
         end if;

         Ent := First_Entity (Holder);
         while Present (Ent) loop
            --  The subtype that renames an actual type (Is_Generic_Actual_
            --  Type is reset when the instance has been analyzed, see Sem_
            --  Ch12.Restore_Private_Views): conservatively, every subtype of
            --  the instance whose base type is declared outside it

            if Is_Type (Ent)
              and then (Is_Generic_Actual_Type (Ent)
                         or else
                           (Nkind (Parent (Ent)) = N_Subtype_Declaration
                             and then not Scope_Within_Or_Same
                                            (Scope (Base_Type (Ent)), Holder)))
            then
               if not Is_Inert_Type (Ent) then
                  return False;
               end if;

            elsif Is_Overloadable (Ent)
              and then Is_Generic_Actual_Subprogram (Ent)
            then
               return False;

            --  The actual of a formal package (not the renaming of the
            --  instance by the name of the generic unit)

            elsif Ekind (Ent) = E_Package
              and then Present (Renamed_Entity (Ent))
              and then Renamed_Entity (Ent) not in Inst | Holder
            then
               return False;

            --  The actual of a formal object (the objects declared by the
            --  generic itself are of its own types, built from the actual
            --  types checked above)

            elsif Ekind (Ent) in E_Constant | E_Variable
              and then Nkind (Parent (Ent)) in N_Object_Declaration
                                             | N_Object_Renaming_Declaration
              and then Present
                         (Corresponding_Generic_Association (Parent (Ent)))
              and then not Is_Inert_Type (Etype (Ent))
            then
               return False;
            end if;

            Next_Entity (Ent);
         end loop;

         return True;
      end Instance_Is_Safe;

      ------------------------
      -- Subprogram_Is_Safe --
      ------------------------

      function Subprogram_Is_Safe (Subp : Entity_Id) return Boolean is
         Form : Entity_Id;
      begin
         Form := First_Formal (Subp);
         while Present (Form) loop
            if not Type_Is_Safe (Etype (Form)) then
               return False;
            end if;

            Next_Formal (Form);
         end loop;

         return Ekind (Subp) /= E_Function or else Type_Is_Safe (Etype (Subp));
      end Subprogram_Is_Safe;

      --  Local variables

      S : Entity_Id;

   --  Start of processing for Is_Safe_Run_Time_Entity

   begin
      if not In_Internal_Unit (E) then
         return False;
      end if;

      --  Calls through the soft links that the expanded code makes: the
      --  tasking run time sets them to its own subprograms

      if Ekind (E) in E_Constant | E_Variable then
         if Starts (Unit_Of (E), "system.soft_links%") then
            Get_Name_String (Chars (E));

            return Name_Buffer (1 .. Name_Len) in "abort_defer"
                                                | "abort_undefer"
                                                | "lock_task"
                                                | "unlock_task"
                                                | "check_abort_status"
                                                | "get_current_excep"
                                                | "get_jmpbuf_address"
                                                | "set_jmpbuf_address"
                                                | "get_sec_stack"
                                                | "set_sec_stack"
                                                | "get_stack_info"
                                                | "initialize_rts_lock"
                                                | "finalize_rts_lock"
                                                | "acquire_rts_lock"
                                                | "release_rts_lock"
                                                | "task_name";
         end if;

         --  Other objects (storage pools of the library)

         return not In_Unsafe_Unit (E);
      end if;

      --  Instances of generic units of the library made by the program

      S := E;
      while Present (S) and then S /= Standard_Standard loop
         if Ekind (S) in E_Function | E_Package | E_Procedure
           and then Is_Generic_Instance (S)
           and then Made_By_Program (S)
           and then not Instance_Is_Safe (S)
         then
            return False;
         end if;

         S := Scope (S);
      end loop;

      --  The subprograms of System.Finalization_Primitives that finalize
      --  objects call their finalization procedures, the others do not

      if Starts (Unit_Of (E), "system.finalization_primitives%") then
         Get_Name_String (Chars (E));
         return Name_Len < 8 or else Name_Buffer (1 .. 8) /= "finalize";

      elsif In_Unsafe_Unit (E) then
         return False;

      --  The subprograms that raise an exception execute the exception
      --  actions registered by the program (GNAT.Exception_Actions)

      elsif Starts (Unit_Of (E), "ada.exceptions%")
        or else Starts (Unit_Of (E), "system.assertions%")
      then
         Get_Name_String (Chars (E));

         return not
           ((Name_Len >= 5 and then Name_Buffer (1 .. 5) = "raise")
             or else
            (Name_Len >= 7 and then Name_Buffer (1 .. 7) = "reraise"));

      elsif Is_Intrinsic_Subprogram (E) then
         return True;

      elsif Is_Subprogram_Or_Entry (E) then
         return Subprogram_Is_Safe (E);
      end if;

      return False;
   end Is_Safe_Run_Time_Entity;

   ----------------------------
   -- Is_Statement_Temporary --
   ----------------------------

   function Is_Statement_Temporary (Obj : Node_Id; N : Node_Id)
     return Boolean
   is
      --  Local variables

      Decl : Node_Id;
      E    : Entity_Id;

   --  Start of processing for Is_Statement_Temporary

   begin
      --  Result of a function call: Rnn.all, with
      --    Rnn : constant <access type> := F (...)'Reference;

      if Nkind (Obj) = N_Explicit_Dereference
        and then Is_Entity_Name (Prefix (Obj))
      then
         E := Entity (Prefix (Obj));

         if Ekind (E) /= E_Constant then
            return False;
         end if;

         Decl := Parent (E);

         if Nkind (Decl) /= N_Object_Declaration
           or else Nkind (Expression (Decl)) /= N_Reference
           or else Nkind (Prefix (Expression (Decl))) /= N_Function_Call
         then
            return False;
         end if;

      --  Temporary in which an aggregate is built, or that holds the value of
      --  the source of an assignment whose target is evaluated afterwards
      --  (see Capture_Assignment_Source); the latter is used only by N.

      elsif Is_Entity_Name (Obj) then
         E := Entity (Obj);

         if Is_Captured_Source (E, N) then
            return True;

         elsif Ekind (E) /= E_Variable
           or else No (Last_Aggregate_Assignment (E))
         then
            return False;
         end if;

         Decl := Parent (E);

      else
         return False;
      end if;

      --  The object must have been declared during the expansion of N, in
      --  the transient scope created for N, which finalizes it.

      return not Comes_From_Source (E)
        and then Nkind (Decl) = N_Object_Declaration
        and then Scope_Is_Transient
        and then Node_To_Be_Wrapped = N
        and then Is_List_Member (Decl)
        and then List_Containing (Decl) =
                   Scope_Stack.Table (Scope_Stack.Last).Actions_To_Be_Wrapped
                     (Before);
   end Is_Statement_Temporary;

   ------------------------
   -- Is_Template_Entity --
   ------------------------

   function Is_Template_Entity (E : Entity_Id) return Boolean is
   begin
      return Present (Scope (E)) and then In_Template_Scope (Scope (E));
   end Is_Template_Entity;

   ----------------------
   -- Is_Template_Unit --
   ----------------------

   function Is_Template_Unit (E : Entity_Id) return Boolean is
   begin
      return Is_Generic_Unit (E)
        or else (Is_Subprogram (E)
                  and then Present (Unit_Declaration_Node (E))
                  and then Nkind (Unit_Declaration_Node (E)) =
                             N_Generic_Subprogram_Declaration);
   end Is_Template_Unit;

   -----------------------
   -- Is_User_Code_Node --
   -----------------------

   function Is_User_Code_Node (Nod : Node_Id) return Boolean is
   begin
      case Nkind (Nod) is
         when N_Entry_Call_Statement
            | N_Function_Call
            | N_Procedure_Call_Statement
         =>
            return Call_May_Run_User_Code (Nod);

         --  A user-defined operator that has not been rewritten as a call

         when N_Op =>
            return Present (Entity (Nod))
              and then Ekind (Entity (Nod)) /= E_Operator
              and then not Is_Intrinsic_Subprogram (Entity (Nod));

         --  An allocator with a user-defined storage pool

         when N_Allocator =>
            return Allocator_May_Run_User_Code (Nod);

         when others =>
            return False;
      end case;
   end Is_User_Code_Node;

   ----------------------------
   -- Is_Known_Length_Source --
   ----------------------------

   function Is_Known_Length_Source
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean
   is
   begin
      if not Null_Inclusions_Used then
         return False;

      elsif Is_Access_Type (Typ) then
         return Is_Optional_Wrapper_Access (Base_Type (Typ))
           and then not Is_Frozen (Designated_Type (Typ));

      else
         return Must_Not_Freeze (N)
           and then Nkind (Parent (N)) = N_Procedure_Call_Statement
           and then Is_Entity_Name (Name (Parent (N)))
           and then Is_Invariant_Procedure (Entity (Name (Parent (N))));
      end if;
   end Is_Known_Length_Source;

   -------------------------------
   -- Known_In_Optional_Subtype --
   -------------------------------

   function Known_In_Optional_Subtype
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean
   is
      function Is_Conditional_Target (P : Node_Id) return Boolean is
        (Nkind (P) = N_Identifier
          and then Ekind (Entity (P)) = E_Variable
          and then not Comes_From_Source (Entity (P))
          and then Nkind (Parent (Entity (P))) = N_Object_Declaration
          and then No_Initialization (Parent (Entity (P))));
      --  True for the pointer, assigned in each branch, that designates the
      --  value of a conditional expression

      Alt : Node_Id;
      Has : Node_Id;
      Val : Node_Id;

   begin
      if No (Optional_Scalar_Subtype (Typ)) then
         return True;

      --  The old value of the actual, passed without check

      elsif Is_Part_Of_Out_Formal (N) then
         return False;

      --  (_h => False, _v => <>) or (_h => True, _v => S'(V))

      elsif Is_Optional_Aggregate (N) then
         Has := Expression (First (Component_Associations (N)));

         --  (_p => null) or (_p => new S'(V)), possibly expanded

         if Is_Optional_Wrapper (Typ) then
            Has := Original_Node (Has);

            if Nkind (Has) = N_Allocator
              and then Nkind (Expression (Has)) = N_Qualified_Expression
            then
               return
                 Subtypes_Statically_Compatible
                   (Entity (Subtype_Mark (Expression (Has))),
                    Optional_Scalar_Subtype (Typ));

            --  The allocator is not known anymore in a copy of the aggregate,
            --  which has been built for its subtype.

            else
               return Nkind (Has) = N_Null
                 or else Optional_Subtype_Within (Etype (N), Typ);
            end if;
         end if;

         Val := Expression (Next (First (Component_Associations (N))));

         return
           (Is_Entity_Name (Has) and then Entity (Has) = Standard_False)
             or else
               (Present (Val)
                 and then Present (Etype (Val))
                 and then Is_Scalar_Type (Etype (Val))
                 and then Subtypes_Statically_Compatible
                            (Etype (Val), Optional_Scalar_Subtype (Typ)));
      end if;

      case Nkind (N) is
         when N_Null
            | N_Raise_Expression
            | N_Raise_xxx_Error
         =>
            return True;

         when N_Expanded_Name
            | N_Identifier
         =>
            --  The subtype given in a renaming is not that of the object

            --  (but a return object may be expanded as a renaming)

            if Present (Entity (N))
              and then Is_Object (Entity (N))
              and then Present (Renamed_Object (Entity (N)))
              and then not (Is_Optional_Wrapper (Typ)
                             and then Is_Return_Object (Entity (N)))
            then
               return
                 Known_In_Optional_Subtype (Renamed_Object (Entity (N)), Typ);
            else
               return Optional_Subtype_Within (Etype (N), Typ);
            end if;

         --  Dereferences built by the compiler may designate the value of a
         --  conditional expression. For a boxed optional, the dependent
         --  expressions have been checked (see Sem_Res), and are finalized
         --  too early to be copied. Original_Node is lost in a copy of N, for
         --  example in the allocator made for a return object: there, the
         --  pointer is known by its declaration (see Expand_N_Case_Expression)

         when N_Explicit_Dereference =>
            return
              (Comes_From_Source (N)
                or else (Is_Optional_Wrapper (Typ)
                          and then (Is_Captured_Function_Call (N)
                                     or else Nkind (Original_Node (N)) in
                                               N_Case_Expression
                                             | N_If_Expression
                                     or else Is_Conditional_Target
                                               (Prefix (N)))))
              and then Optional_Subtype_Within (Etype (N), Typ);

         when N_Function_Call
            | N_Indexed_Component
            | N_Qualified_Expression
            | N_Selected_Component
            | N_Type_Conversion
         =>
            return Optional_Subtype_Within (Etype (N), Typ);

         when N_Expression_With_Actions =>
            return Known_In_Optional_Subtype (Expression (N), Typ);

         when N_If_Expression =>
            Val := Next (First (Expressions (N)));
            return Known_In_Optional_Subtype (Val, Typ)
              and then Known_In_Optional_Subtype (Next (Val), Typ);

         when N_Case_Expression =>
            Alt := First (Alternatives (N));
            while Present (Alt) loop
               if not Known_In_Optional_Subtype (Expression (Alt), Typ) then
                  return False;
               end if;

               Next (Alt);
            end loop;

            return True;

         when others =>
            return False;
      end case;
   end Known_In_Optional_Subtype;

   --------------------------
   -- Legal_Null_Inclusion --
   --------------------------

   function Legal_Null_Inclusion
     (Ind      : Node_Id;
      Context  : Node_Id;
      Self_Typ : Entity_Id := Empty) return Boolean
   is
      Loc  : constant Source_Ptr := Sloc (Ind);
      Mark : Node_Id;
      Typ  : Entity_Id;

      Inline_OK : Boolean := True;
      --  False for a formal type: its optional is boxed in the template

      Scalar : Boolean := False;
      --  True for a scalar subtype whose optional is held in line

      Declared : Boolean;
      --  True if a subtype is to be declared for the constraint

      function Names_Component (N : Node_Id) return Traverse_Result;
      --  The current scope is a record type. Abandon the traversal if N is the
      --  name of one of its discriminants, or of a component declared so far.

      ---------------------
      -- Names_Component --
      ---------------------

      function Names_Component (N : Node_Id) return Traverse_Result is
        (if Nkind (N) = N_Identifier
           and then not (Nkind (Parent (N)) in N_Selected_Component
                                             | N_Expanded_Name
                                             | N_Parameter_Association
                          and then Selector_Name (Parent (N)) = N)
           and then Present (Current_Entity_In_Scope (N))
         then Abandon
         else OK);

      function Has_Component_Name is new Traverse_Func (Names_Component);

   --  Start of processing for Legal_Null_Inclusion

   begin
      --  Errors are posted with Error_Msg rather than Error_Msg_N, so that
      --  no node gets Error_Posted set, which would change the analysis that
      --  follows (the declaration is then analyzed as if there were no null
      --  inclusion).

      --  The profile of a generic subprogram, whose wrappers would have to
      --  be declared in its generic formal part (in an instance, they are
      --  declared in the package that wraps the subprogram)

      if Nkind (Context) in N_Function_Specification
                          | N_Parameter_Specification
        and then Is_Generic_Subprogram (Current_Scope)
        and then Nkind (Parent ((if Nkind (Context) = N_Parameter_Specification
                                 then Parent (Context)
                                 else Context)))
                   in N_Generic_Subprogram_Declaration | N_Subprogram_Body
      then
         Error_Msg
           ("null inclusion is not yet supported in the profile of a generic "
            & "subprogram", Loc);
         return False;

      elsif Nkind (Context) = N_Component_Declaration
        and then Is_Protected_Type (Current_Scope)
      then
         Error_Msg
           ("null inclusion is not yet supported for components of "
            & "protected types", Loc);
         return False;

      --  Declare expressions (the wrapper declarations cannot be inserted
      --  there, and the objects would need finalization)

      elsif Nkind (Context) = N_Object_Declaration
        and then Nkind (Parent (Context)) = N_Expression_With_Actions
      then
         Error_Msg ("null inclusion is not yet supported in this context",
                    Loc);
         return False;
      end if;

      if Nkind (Ind) = N_Subtype_Indication then
         Mark := Subtype_Mark (Ind);
      else
         Mark := Ind;
      end if;

      --  The record type being declared, which cannot be analyzed as a
      --  subtype mark yet (current instance).

      if Present (Self_Typ) then
         if Nkind (Mark) = N_Attribute_Reference then
            Error_Msg
              ("null inclusion is not yet supported for class-wide types",
               Loc);
            return False;
         end if;

         Typ := Self_Typ;

      else
         Find_Type (Mark);
         Typ := Entity (Mark);

         --  An error has been posted by Find_Type

         if No (Typ) or else Typ = Any_Type or else not Is_Type (Typ) then
            return False;
         end if;

         --  In an instance, null or E for a formal type E is null or the
         --  actual, which is checked as such (an error is then reported as
         --  an instantiation error).

         Inline_OK :=
           Wrapped_Type (Typ) = Typ and then not Is_Generic_Actual_Type (Typ);
         Typ := Wrapped_Type (Typ);

         --  null or S for a scalar subtype S is a subtype of the wrapper of
         --  the first subtype, which is what is looked up below.

         if Inline_OK and then Is_Inline_Candidate (Typ) then
            Scalar := True;

            if Nkind (Ind) /= N_Subtype_Indication
              and then not Within_First_Subtype (Typ)
            then
               Error_Msg
                 ("null inclusion is not supported for a subtype that may "
                  & "have values outside of its first subtype", Loc);
               return False;

            elsif not In_Current_Unit (Typ, Ind)
              and then Is_Ghost_Entity (Typ)
            then
               Error_Msg
                 ("null inclusion is not yet supported for a Ghost type "
                  & "declared in another unit", Loc);
               return False;
            end if;

            Typ := First_Subtype (Typ);

         --  Likewise for another subtype of a composite type. Its predicate
         --  would not be checked for the values of null or T.

         elsif Is_Other_Composite_Subtype (Typ)
           and then not Has_Predicates (Typ)
         then
            Typ := First_Subtype (Typ);
         end if;
      end if;

      Declared :=
        Nkind (Ind) = N_Subtype_Indication
          and then (Scalar
                     or else (No (Self_Typ)
                               and then Is_Composite_Type (Typ)
                               and then not Is_Incomplete_Type (Typ)
                               and then not Has_Predicates (Typ)));

      if not Check_Wrapped_Type (Typ, Loc, Inline_OK) then
         return False;
      end if;

      --  A boxed wrapper is a controlled type, which allocates its value
      --  with the standard storage pool (see Freeze.Freeze_Entity). An
      --  inline wrapper needs neither.

      if Inline_OK and then Is_Inline_Candidate (Typ) then
         null;

      elsif Heap_Restriction /= "" then
         Error_Msg ("null inclusion " & Heap_Restriction, Loc);
         return False;
      end if;

      --  A subtype with a constraint is declared before the declaration that
      --  contains the null inclusion (see Declare_Constrained_Subtype), out of
      --  the scope of a record type.

      if Declared then
         if No (Insertion_Point (Context)) then
            Error_Msg ("null inclusion is not yet supported in this context",
                       Loc);
            return False;

         elsif Nkind (Context) = N_Component_Declaration
           and then Has_Component_Name (Constraint (Ind)) = Abandon
         then
            if Scalar then
               Error_Msg
                 ("constraint of a scalar component cannot depend on a "
                  & "component or discriminant", Loc);
            else
               Error_Msg
                 ("constraint of an optional component that depends on a "
                  & "component or discriminant is not yet supported", Loc);
            end if;

            return False;
         end if;
      end if;

      --  Constraints on the type being declared, on an incomplete type or on
      --  a type with a predicate

      if Nkind (Ind) = N_Subtype_Indication and then not Declared then
         Error_Msg
           ("null inclusion of a constrained subtype is not yet supported",
            Loc);
         return False;

      --  A type declared in another unit gets a wrapper declared in the
      --  main unit (see Build_Foreign_Wrapper), which needs the full
      --  declaration of the type.

      elsif not In_Current_Unit (Typ, Ind)
        and then (From_Limited_With (Typ)
                   or else (Is_Incomplete_Type (Typ)
                             and then From_Limited_With (Typ)))
      then
         Error_Msg
           ("null inclusion is not supported for a type of a limited view "
            & "(limited with)", Loc);
         return False;

      elsif not In_Current_Unit (Typ, Ind)
        and then not Is_Template_Entity (Typ)
        and then (Is_Incomplete_Type (Typ) or else not Is_Frozen (Typ))
      then
         Error_Msg
           ("null inclusion is not yet supported for an incomplete type "
            & "declared in another unit", Loc);
         return False;

      elsif not In_Current_Unit (Typ, Ind) and then Is_Ghost_Entity (Typ)
      then
         Error_Msg
           ("null inclusion is not yet supported for a Ghost type declared "
            & "in another unit", Loc);
         return False;

      --  Subtypes other than the first subtype, which may add a constraint

      --  The string types of Standard are first subtypes, but their base
      --  type is anonymous (see Cstand).

      --  Likewise for the predefined scalar types which are base types

      elsif not Is_Incomplete_Type (Typ)
        and then not Is_First_Subtype (Typ)
        and then not (Scope (Typ) = Standard_Standard
                       and then Is_Scalar_Type (Typ)
                       and then Typ = Base_Type (Typ))
        and then not (Scope (Typ) = Standard_Standard
                       and then Is_Array_Type (Typ)
                       and then not Is_Constrained (Typ)
                       and then not Is_Itype (Typ))
      then
         if Is_Constrained (Typ)
           and then not Is_Constrained (First_Subtype (Typ))
         then
            Error_Msg
              ("null inclusion of a constrained subtype is not yet "
               & "supported", Loc);
         else
            Error_Msg
              ("null inclusion is not yet supported for a subtype other "
               & "than a first subtype", Loc);
         end if;

         return False;

      --  A new wrapper must be declared before a declaration in a
      --  declarative list (see Insertion_Point). This is not possible for
      --  example for a library-level subprogram, or an accept statement.

      elsif No (Existing_Wrapper (Typ))
        and then In_Current_Unit (Typ, Ind)
        and then No (Insertion_Point (Context))
      then
         Error_Msg ("null inclusion is not yet supported in this context",
                    Loc);
         return False;
      end if;

      return True;
   end Legal_Null_Inclusion;

   ------------------------
   -- Make_Block_Address --
   ------------------------

   function Make_Block_Address (Ptr : Node_Id) return Node_Id is
      Deref : constant Node_Id := Make_Explicit_Dereference (Sloc (Ptr), Ptr);

   begin
      --  The type of the block must not be frozen in a body that belongs to
      --  another type: its freeze actions contain declarations and bodies of
      --  its own scope. The address does not need it.

      if In_Early_Body then
         Set_Must_Not_Freeze (Deref);
      end if;

      return
        Make_Attribute_Reference (Sloc (Ptr),
          Prefix         => Deref,
          Attribute_Name => Name_Address);
   end Make_Block_Address;

   --------------------------
   -- Make_Boxed_Aggregate --
   --------------------------

   function Make_Boxed_Aggregate
     (S   : Entity_Id;
      Val : Node_Id) return Node_Id
   is
      Loc : constant Source_Ptr := Sloc (Val);

   begin
      return
        Make_Aggregate (Loc,
          Component_Associations => New_List (
            Make_Component_Association (Loc,
              Choices    => New_List (
                Make_Identifier (Loc, Wrapper_Component_Name)),
              Expression =>
                Make_Allocator (Loc,
                  Expression =>
                    Make_Qualified_Expression (Loc,
                      Subtype_Mark => New_Occurrence_Of (S, Loc),
                      Expression   => Val)))));
   end Make_Boxed_Aggregate;

   ------------------------
   -- Make_Component_Ref --
   ------------------------

   function Make_Component_Ref (Pref : Node_Id) return Node_Id is
   begin
      return
        Make_Selected_Component (Sloc (Pref),
          Prefix        => Pref,
          Selector_Name =>
            Make_Identifier (Sloc (Pref), Wrapper_Component_Name));
   end Make_Component_Ref;

   -------------------------
   -- Make_Designated_Ref --
   -------------------------

   function Make_Designated_Ref (Pref : Node_Id) return Node_Id is
   begin
      return
        Make_Explicit_Dereference (Sloc (Pref),
          Prefix => Make_Component_Ref (Pref));
   end Make_Designated_Ref;

   ---------------------
   -- Make_Group_Pins --
   ---------------------

   function Make_Group_Pins
     (C_Typ    : Entity_Id;
      Full_Ref : Node_Id;
      Loc      : Source_Ptr) return List_Id
   is
      U      : constant Entity_Id := Underlying_Type (C_Typ);
      Result : constant List_Id   := New_List;

      function Ref return Node_Id;
      --  Full_Ref, converted to the full view of C_Typ if it is a private
      --  type (whose components are selected)

      procedure Component_List_Pins (CL : Node_Id; Stmts : List_Id);
      --  Append to Stmts the group pins of the components of record
      --  component list CL

      ---------
      -- Ref --
      ---------

      function Ref return Node_Id is
      begin
         if Present (U) and then U /= C_Typ and then Is_Private_Type (C_Typ)
         then
            return Unchecked_Convert_To (U, New_Copy_Tree (Full_Ref));
         else
            return Full_Ref;
         end if;
      end Ref;

      -------------------------
      -- Component_List_Pins --
      -------------------------

      procedure Component_List_Pins (CL : Node_Id; Stmts : List_Id) is
         Alts : List_Id;
         Item : Node_Id;
         Var  : Node_Id;
         Vrt  : Node_Id;

      begin
         Item := First_Non_Pragma (Component_Items (CL));
         while Present (Item) loop
            if Nkind (Item) = N_Component_Declaration then
               Append_List_To (Stmts,
                 Make_Group_Pins
                   (Etype (Defining_Identifier (Item)),
                    Make_Selected_Component (Loc,
                      Prefix        => New_Copy_Tree (Ref),
                      Selector_Name =>
                        Make_Identifier (Loc,
                          Chars (Defining_Identifier (Item)))),
                    Loc));
            end if;

            Next_Non_Pragma (Item);
         end loop;

         Vrt := Variant_Part (CL);

         if Present (Vrt) then
            Alts := New_List;
            Var  := First_Non_Pragma (Variants (Vrt));
            while Present (Var) loop
               declare
                  Var_Stmts : constant List_Id := New_List;
               begin
                  Component_List_Pins (Component_List (Var), Var_Stmts);

                  if Is_Empty_List (Var_Stmts) then
                     Append_To (Var_Stmts, Make_Null_Statement (Loc));
                  end if;

                  Append_To (Alts,
                    Make_Case_Statement_Alternative (Loc,
                      Discrete_Choices =>
                        New_Copy_List_Tree (Discrete_Choices (Var)),
                      Statements       => Var_Stmts));
               end;

               Next_Non_Pragma (Var);
            end loop;

            Append_To (Stmts,
              Make_Case_Statement (Loc,
                Expression   =>
                  Make_Selected_Component (Loc,
                    Prefix        => New_Copy_Tree (Ref),
                    Selector_Name =>
                      Make_Identifier (Loc, Chars (Name (Vrt)))),
                Alternatives => Alts));
         end if;
      end Component_List_Pins;

      --  Local variables

      Addr : Node_Id;
      Decl : Node_Id;

   --  Start of processing for Make_Group_Pins

   begin
      if No (U) then
         null;

      --  Generate:
      --    if Ref._p /= null then
      --       Pin_Group (Ref._p.all'Address);
      --    end if;

      elsif Is_Optional_Wrapper (U) then
         Addr :=
           Make_Block_Address
             (Make_Selected_Component (Loc,
                Prefix        => New_Copy_Tree (Ref),
                Selector_Name =>
                  Make_Identifier (Loc, Wrapper_Component_Name)));

         --  The statements may be in the body of Deep_Adjust, analyzed before
         --  the type of the block is frozen. It must not be frozen there: its
         --  freeze actions contain bodies that belong to its own scope.

         Set_Must_Not_Freeze (Prefix (Addr));

         Append_To (Result,
           Make_If_Statement (Loc,
             Condition       =>
               Make_Op_Ne (Loc,
                 Left_Opnd  =>
                   Make_Selected_Component (Loc,
                     Prefix        => New_Copy_Tree (Ref),
                     Selector_Name =>
                       Make_Identifier (Loc, Wrapper_Component_Name)),
                 Right_Opnd => Make_Null (Loc)),
             Then_Statements => New_List (
               Make_Procedure_Call_Statement (Loc,
                 Name                   =>
                   New_Occurrence_Of (RTE (RE_Pin_Group), Loc),
                 Parameter_Associations => New_List (Addr)))));

      elsif not Has_Optional_Component (Base_Type (U)) then
         null;

      elsif Is_Record_Type (U) then
         Decl := Parent (Base_Type (U));

         while Nkind (Decl) = N_Full_Type_Declaration
           and then Nkind (Type_Definition (Decl)) =
                      N_Derived_Type_Definition
           and then No (Record_Extension_Part (Type_Definition (Decl)))
         loop
            Decl :=
              Parent (Base_Type (Etype (Defining_Identifier (Decl))));
         end loop;

         if Nkind (Decl) = N_Full_Type_Declaration
           and then Nkind (Type_Definition (Decl)) = N_Record_Definition
           and then Present (Component_List (Type_Definition (Decl)))
         then
            Component_List_Pins
              (Component_List (Type_Definition (Decl)), Result);
         end if;

      --  Generate:
      --    for J1 in Ref'Range (1) loop ...
      --       <group pins of Ref (J1, ...)>
      --    end loop;

      elsif Is_Array_Type (U) then
         declare
            Dims  : constant Pos := Number_Dimensions (U);
            Idx   : array (1 .. Dims) of Name_Id;
            Elm   : constant Node_Id :=
              Make_Indexed_Component (Loc,
                Prefix      => New_Copy_Tree (Ref),
                Expressions => New_List);
            Stmts : List_Id;

         begin
            for Dim in 1 .. Dims loop
               Idx (Dim) := New_Internal_Name ('J');
               Append_To (Expressions (Elm),
                 Make_Identifier (Loc, Idx (Dim)));
            end loop;

            Stmts := Make_Group_Pins (Component_Type (U), Elm, Loc);

            for Dim in reverse 1 .. Dims loop
               Stmts := New_List (
                 Make_Loop_Statement (Loc,
                   Iteration_Scheme =>
                     Make_Iteration_Scheme (Loc,
                       Loop_Parameter_Specification =>
                         Make_Loop_Parameter_Specification (Loc,
                           Defining_Identifier         =>
                             Make_Defining_Identifier (Loc, Idx (Dim)),
                           Discrete_Subtype_Definition =>
                             Make_Attribute_Reference (Loc,
                               Prefix         => New_Copy_Tree (Ref),
                               Attribute_Name => Name_Range,
                               Expressions    => New_List (
                                 Make_Integer_Literal (Loc, Dim))))),
                   Statements       => Stmts,
                   End_Label        => Empty));
            end loop;

            Append_List_To (Result, Stmts);
         end;
      end if;

      return Result;
   end Make_Group_Pins;

   ----------------------------------
   -- Make_Default_Predicate_Check --
   ----------------------------------

   function Make_Default_Predicate_Check
     (Target : Node_Id;
      Typ    : Entity_Id) return Node_Id
   is
      Loc : constant Source_Ptr := Sloc (Target);
      Arg : constant Node_Id    := New_Copy_Tree (Target);
      Chk : Node_Id;

   begin
      --  Predicate_Check_In_Scope wants an expression from source

      Set_Comes_From_Source (Arg, True);
      Chk := Make_Predicate_Check (Typ, Arg);

      if Restriction_Active (No_Exception_Propagation) then
         return Chk;
      end if;

      --  Generate:
      --    begin
      --       pragma Check (Dynamic_Predicate, SPredicate (Target));
      --    exception
      --       when others =>
      --          TNIF (Target);
      --          raise;
      --    end;

      return
        Make_Block_Statement (Loc,
          Handled_Statement_Sequence =>
            Make_Handled_Sequence_Of_Statements (Loc,
              Statements         => New_List (Chk),
              Exception_Handlers => New_List (
                Make_Exception_Handler (Loc,
                  Exception_Choices => New_List (Make_Others_Choice (Loc)),
                  Statements        => New_List (
                    Make_Procedure_Call_Statement (Loc,
                      Name                   =>
                        New_Occurrence_Of
                          (Optional_Wrapper_Finalize (Base_Type (Typ)), Loc),
                      Parameter_Associations => New_List (
                        New_Copy_Tree (Target))),
                    Make_Raise_Statement (Loc))))));
   end Make_Default_Predicate_Check;

   ----------------------------------
   -- Make_Inherited_Actual_Checks --
   ----------------------------------

   function Make_Inherited_Actual_Checks
     (Ref  : Node_Id;
      Typ  : Entity_Id;
      From : Entity_Id) return List_Id
   is
      D : Entity_Id;
      S : Entity_Id;

   begin
      if not Is_Inline_Optional (Typ) then
         return New_List;
      end if;

      D := First_Subtype (Optional_Value_Type (From));
      S := Optional_Value_Subtype (Typ);

      --  The values of a type derived from S, not from S'Base, belong to S and
      --  satisfy its predicate.

      if Is_Derived_From_Subtype (D, S) then
         return New_List;
      end if;

      Freeze_Before (Ref, S);

      return
        Make_Value_Checks
          (Ref, S,
           Check_Range     => not In_Subrange_Of (D, S),
           Check_Predicate => Predicate_Enabled (S));
   end Make_Inherited_Actual_Checks;

   ------------------------------------
   -- Make_Inherited_Optional_Checks --
   ------------------------------------

   function Make_Inherited_Optional_Checks
     (Ref  : Node_Id;
      Typ  : Entity_Id;
      From : Entity_Id) return List_Id
   is
      D : constant Entity_Id := First_Subtype (Optional_Value_Type (Typ));

   begin
      return
        Make_Value_Checks
          (Ref, D,
           Check_Range     =>
             Is_Inline_Optional (Typ)
               and then
                 Value_Range_Check_Needed (D, Optional_Value_Type (From)),
           Check_Predicate => Predicate_Enabled (D));
   end Make_Inherited_Optional_Checks;

   ---------------------------
   -- Make_Inline_Aggregate --
   ---------------------------

   function Make_Inline_Aggregate (Val : Node_Id) return Node_Id is
      Loc : constant Source_Ptr := Sloc (Val);

   begin
      return
        Make_Aggregate (Loc,
          Component_Associations => New_List (
            Make_Component_Association (Loc,
              Choices    => New_List (
                Make_Identifier (Loc, Name_Find ("_h"))),
              Expression => New_Occurrence_Of (Standard_True, Loc)),
            Make_Component_Association (Loc,
              Choices    => New_List (
                Make_Identifier (Loc, Name_Find ("_v"))),
              Expression => Val)));
   end Make_Inline_Aggregate;

   ----------------------------
   -- Make_Inline_Definition --
   ----------------------------

   function Make_Inline_Definition
     (Typ : Entity_Id;
      Loc : Source_Ptr) return Node_Id
   is
      function Component
        (Name    : String;
         Subtyp  : Entity_Id;
         Default : Node_Id) return Node_Id
      is
        (Make_Component_Declaration (Loc,
           Defining_Identifier  =>
             Make_Defining_Identifier (Loc, Name_Find (Name)),
           Component_Definition =>
             Make_Component_Definition (Loc,
               Aliased_Present    => False,
               Subtype_Indication => New_Occurrence_Of (Subtyp, Loc)),
           Expression           => Default));
      --  Build the declaration of a component

   begin
      return
        Make_Record_Definition (Loc,
          Component_List =>
            Make_Component_List (Loc,
              Component_Items => New_List (
                Component
                  ("_h", Standard_Boolean,
                   New_Occurrence_Of (Standard_False, Loc)),
                Component ("_v", Typ, Empty))));
   end Make_Inline_Definition;

   --------------------------
   -- Make_Inline_Equality --
   --------------------------

   function Make_Inline_Equality
     (Typ       : Entity_Id;
      Lhs, Rhs  : Node_Id;
      Primitive : Boolean   := False;
      Outer     : Entity_Id := Empty) return Node_Id
   is
      Loc : constant Source_Ptr := Sloc (Lhs);

      function Copy_Of (Opnd : Node_Id; Decls : List_Id) return Node_Id;
      --  Append to Decls the declaration of a constant initialized with
      --  Opnd, and return a reference to it.

      function Is_Vol (T : Entity_Id) return Boolean is
        (Present (T)
          and then (Treat_As_Volatile (T)
                     or else Has_Volatile_Components (T)
                     or else (Is_Access_Type (T)
                               and then Is_Vol (Designated_Type (T)))));
      --  True if type T is volatile, or has volatile components, or is an
      --  access type (whose values are dereferenced implicitly) designating
      --  such a type

      function Is_Volatile_Part (Opnd : Node_Id) return Boolean;
      --  True if name Opnd goes through something volatile. The nodes built
      --  for the components of a record or of an array have no type yet.

      -------------
      -- Copy_Of --
      -------------

      function Copy_Of (Opnd : Node_Id; Decls : List_Id) return Node_Id is
         Tmp : constant Entity_Id := Make_Temporary (Loc, 'R');

      begin
         Append_To (Decls,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Tmp,
             Constant_Present    => True,
             Object_Definition   => New_Occurrence_Of (Base_Type (Typ), Loc),
             Expression          => New_Copy_Tree (Opnd)));
         return New_Occurrence_Of (Tmp, Loc);
      end Copy_Of;

      ----------------------
      -- Is_Volatile_Part --
      ----------------------

      function Is_Volatile_Part (Opnd : Node_Id) return Boolean is
      begin
         if Nkind (Opnd) in N_Has_Etype and then Is_Vol (Etype (Opnd)) then
            return True;
         end if;

         case Nkind (Opnd) is
            when N_Expanded_Name | N_Identifier =>
               return Present (Entity (Opnd))
                 and then Is_Object (Entity (Opnd))
                 and then (Treat_As_Volatile (Entity (Opnd))
                            or else Has_Volatile_Components (Entity (Opnd))
                            or else Is_Vol (Etype (Entity (Opnd))));

            when N_Selected_Component =>
               return Is_Volatile_Part (Selector_Name (Opnd))
                 or else Is_Volatile_Part (Prefix (Opnd));

            when N_Explicit_Dereference
               | N_Indexed_Component
            =>
               return Is_Volatile_Part (Prefix (Opnd));

            when N_Type_Conversion
               | N_Unchecked_Type_Conversion
            =>
               return Is_Volatile_Part (Expression (Opnd));

            when others =>
               return False;
         end case;
      end Is_Volatile_Part;

   --  Start of processing for Make_Inline_Equality

   begin
      --  The operands that have not been captured are the components of the
      --  enclosing objects that are compared. Generate:

      --    do
      --       L : constant TNI := Lhs;
      --       R : constant TNI := Rhs;
      --    in <equality of L and R>

      if Is_Vol (Outer)
        or else Is_Volatile_Part (Lhs)
        or else Is_Volatile_Part (Rhs)
      then
         declare
            Decls : constant List_Id := New_List;
            L     : constant Node_Id := Copy_Of (Lhs, Decls);
            R     : constant Node_Id := Copy_Of (Rhs, Decls);

         begin
            return
              Make_Expression_With_Actions (Loc,
                Actions    => Decls,
                Expression => Make_Inline_Equality (Typ, L, R, Primitive));
         end;
      end if;

      return
        Make_And_Then (Loc,
          Left_Opnd  =>
            Make_Op_Eq (Loc,
              Left_Opnd  => Make_Inline_Has (New_Copy_Tree (Lhs)),
              Right_Opnd => Make_Inline_Has (New_Copy_Tree (Rhs))),
          Right_Opnd =>
            Make_Or_Else (Loc,
              Left_Opnd  =>
                Make_Op_Not (Loc,
                  Right_Opnd => Make_Inline_Has (New_Copy_Tree (Lhs))),
              Right_Opnd =>
                Make_Value_Equality
                  (Typ       => Optional_Value_Type (Typ),
                   Lhs       =>
                     Make_Inline_Value
                       (New_Copy_Tree (Lhs), Checked => False),
                   Rhs       =>
                     Make_Inline_Value
                       (New_Copy_Tree (Rhs), Checked => False),
                   Primitive => Primitive)));
   end Make_Inline_Equality;

   ---------------------
   -- Make_Inline_Has --
   ---------------------

   function Make_Inline_Has (Pref : Node_Id) return Node_Id is
   begin
      return
        Make_Selected_Component (Sloc (Pref),
          Prefix        => Pref,
          Selector_Name => Make_Identifier (Sloc (Pref), Name_Find ("_h")));
   end Make_Inline_Has;

   -----------------------
   -- Make_Inline_Value --
   -----------------------

   function Make_Inline_Value
     (Pref    : Node_Id;
      Checked : Boolean := True) return Node_Id
   is
      N : constant Node_Id :=
        Make_Selected_Component (Sloc (Pref),
          Prefix        => Pref,
          Selector_Name => Make_Identifier (Sloc (Pref), Name_Find ("_v")));

   begin
      if Checked then
         Set_Do_Optional_Value_Check (N);
      end if;

      return N;
   end Make_Inline_Value;

   -------------------------
   -- Make_Mixed_Equality --
   -------------------------

   function Make_Mixed_Equality (N : Node_Id) return Node_Id is
      Loc : constant Source_Ptr := Sloc (N);

      Left_Is_Opt : Boolean;
      Opt         : Node_Id;
      Opt_Val     : Node_Id;
      Typ         : Entity_Id;
      Val         : Node_Id;
      Value_Eq    : Node_Id;

   begin
      Mixed_Operands (N, Opt, Val);

      --  The operands of a user-defined equality are passed in the order of
      --  the source: it may not be symmetric.

      Left_Is_Opt := Opt = Left_Opnd (N);

      --  A scalar optional: Opt._h and then Opt._v = Val

      if Is_Inline_Optional (Base_Type (Etype (Opt))) then
         Opt_Val := Make_Inline_Value (New_Copy_Tree (Opt), Checked => False);
         Value_Eq :=
           Make_And_Then (Loc,
             Left_Opnd  => Make_Inline_Has (New_Copy_Tree (Opt)),
             Right_Opnd =>
               Make_Value_Equality
                 (Typ       => Optional_Value_Type (Etype (Opt)),
                  Lhs       =>
                    (if Left_Is_Opt then Opt_Val else New_Copy_Tree (Val)),
                  Rhs       =>
                    (if Left_Is_Opt then New_Copy_Tree (Val) else Opt_Val),
                  Primitive => True));

         if Nkind (N) = N_Op_Ne then
            Value_Eq := Make_Op_Not (Loc, Right_Opnd => Value_Eq);
         end if;

         return Value_Eq;
      end if;

      Typ := Optional_Designated_Type (Etype (Opt));

      Value_Eq := Empty;

      --  As in Expand_Optional_Equality

      Opt_Val := Make_Designated_Ref (New_Copy_Tree (Opt));

      if not (Is_Array_Type (Typ) and then Has_Abstract_Equality (Typ)) then
         Value_Eq :=
           (if Left_Is_Opt
            then Build_Eq_Call (Typ, Loc, Opt_Val, New_Copy_Tree (Val))
            else Build_Eq_Call (Typ, Loc, New_Copy_Tree (Val), Opt_Val));
      end if;

      if No (Value_Eq) then
         Value_Eq :=
           Make_Op_Eq (Loc,
             Left_Opnd  =>
               (if Left_Is_Opt then Opt_Val else New_Copy_Tree (Val)),
             Right_Opnd =>
               (if Left_Is_Opt then New_Copy_Tree (Val) else Opt_Val));
      end if;

      if Nkind (N) = N_Op_Ne then
         Value_Eq := Make_Op_Not (Loc, Right_Opnd => Value_Eq);
      end if;

      return
        Make_If_Expression (Loc,
          Expressions => New_List (
            Make_Op_Eq (Loc,
              Left_Opnd  => Make_Component_Ref (New_Copy_Tree (Opt)),
              Right_Opnd => Make_Null (Loc)),
            New_Occurrence_Of
              ((if Nkind (N) = N_Op_Ne
                then Standard_True
                else Standard_False), Loc),
            Value_Eq));
   end Make_Mixed_Equality;

   -------------------------
   -- Make_Null_Inclusion --
   -------------------------

   procedure Make_Null_Inclusion
     (Ind      : Node_Id;
      Context  : Node_Id;
      Self_Typ : Entity_Id := Empty)
   is
      Loc : constant Source_Ptr := Sloc (Ind);

      Shared : constant Boolean := Ghost_Config.Ghost_Mode /= Ignore;
      --  A wrapper created in ignored Ghost code is removed with that code,
      --  so it must not be reused by other null inclusions.

      Decl   : Node_Id;
      Pushed : Boolean;
      Scop   : Entity_Id;
      Sub    : Entity_Id := Empty;
      Typ    : Entity_Id;
      W      : Entity_Id;

      function Declared_In_Region return Boolean is
        (not Is_Generic_Type (Typ)
          and then Is_List_Member (Parent (Typ))
          and then Nkind (Parent (Typ)) in N_Full_Type_Declaration
                                         | N_Private_Extension_Declaration
                                         | N_Private_Type_Declaration
                                         | N_Subtype_Declaration);
      --  True unless Typ is a formal type or an incomplete type

   begin
      --  The extension is not supported by the expansion of GNATprove mode
      --  (-gnatd.F), which does not make the optional wrappers

      if GNATprove_Mode then
         Error_Msg_N
           ("null inclusion is not supported in formal verification mode",
            Ind);
         return;
      end if;

      Null_Inclusions_Used := True;

      if Present (Self_Typ) then
         Typ := Self_Typ;
      else
         Typ :=
           Wrapped_Type (Entity (if Nkind (Ind) = N_Subtype_Indication
                                 then Subtype_Mark (Ind) else Ind));

         --  For another subtype, the wrapper is that of the first subtype

         if Is_Scalar_Type (Typ) or else Is_Other_Composite_Subtype (Typ)
         then
            Sub := Typ;
            Typ := First_Subtype (Typ);
         end if;

         if Nkind (Ind) = N_Subtype_Indication then
            Sub := Declare_Constrained_Subtype (Ind, Context);

            if No (Sub) then
               Rewrite (Ind, New_Occurrence_Of (Any_Type, Loc));
               return;
            end if;
         end if;
      end if;

      W := Existing_Wrapper (Typ);

      --  There is a single wrapper for each type, whatever the context of the
      --  null inclusion (template, instance, nested construct, other unit),
      --  so that all the null inclusions of the type denote the same type. It
      --  must be declared before all of them in the tree translated by the
      --  back end, whereas they are not analyzed in this order (the bodies
      --  of the instances of a spec, for example, are analyzed after those of
      --  the main unit). So its place depends on the type only:

      --  * A type declared in the main unit or in its spec, or in the unit of
      --    the null inclusion: next to the type, in its declarative region
      --    (see Build_Adjacent_Wrapper). If it is the unit of the null
      --    inclusion but not the main unit, this declaration gets no code
      --    here, and the compilation of that unit makes the same one.

      --  * A type declared in another unit (or in Standard): in the main unit,
      --    which gets a link-once copy, before its declarations (see Build_
      --    Foreign_Wrapper).

      --  A type of a generic template is in the first case, also when its
      --  unit is another one (the parent of a generic child unit): its
      --  wrapper is an entity of the template, without code. The null
      --  inclusion is processed again in each instance, where it denotes the
      --  wrapper of the type of the instance, or of the actual type (see
      --  Wrapped_Type and Process_Null_Inclusion). A generic unit that is
      --  compiled gets no code at all (see Build_Foreign_Wrapper).

      --  The exceptions, for which the wrapper is declared before the
      --  declaration that contains the null inclusion, are:

      --  * the record type being declared (Self_Typ), and an incomplete type,
      --    whose completion comes later;

      --  * a formal type, as the generic formal part cannot contain another
      --    declaration;

      --  * the copy of a subprogram body analyzed for front-end inlining,
      --    which is discarded with the wrapper: nothing real may be declared
      --    during its analysis.

      if Present (W) then
         null;

      elsif No (Self_Typ)
        and then not Is_Template_Entity (Typ)
        and then not In_Current_Unit (Typ, Ind)
        and then not In_Extended_Main_Code_Unit (Typ)
      then
         W := Build_Foreign_Wrapper (Typ);

      elsif No (Self_Typ)
        and then Declared_In_Region
        and then (not Inside_A_Generic
                   or else In_Generic_Template
                   or else not In_Current_Unit (Typ, Ind))
      then
         W := Build_Adjacent_Wrapper (Typ, Ind);

      else
         Decl := Insertion_Point (Context);
         Scop := Wrapper_Scope (Decl);

         --  The wrapper of a formal type is declared in the outermost
         --  construct of the template that does not contain the type, so that
         --  it can be used after the null inclusion.

         if No (Self_Typ) and then Is_Generic_Type (Typ) then
            declare
               Ent : Entity_Id;
               P   : Node_Id := Parent (Decl);

            begin
               while Present (P) loop
                  if Nkind (P) in N_Generic_Package_Declaration
                                | N_Generic_Subprogram_Declaration
                                | N_Package_Body
                                | N_Package_Declaration
                                | N_Protected_Body
                                | N_Subprogram_Body
                                | N_Task_Body
                    and then Nkind (Parent (P)) /= N_Protected_Body
                  then
                     Ent := Unique_Defining_Entity (P);

                     exit when not Is_List_Member (P)
                       or else Scope_Within_Or_Same (Scope (Typ), Ent);

                     Decl := P;
                     Scop := Scope (Ent);
                  end if;

                  P := Parent (P);
               end loop;
            end;
         end if;

         Pushed := Scop /= Current_Scope;

         if Pushed then
            Push_Scope (Scop);
         end if;

         --  The full view of a private type has no incomplete view: its entity
         --  is that of the private type declaration, which already precedes
         --  the wrapper, and is designated directly, as by an anonymous access
         --  component (see Sem_Ch3.Check_Anonymous_Access_Component).

         W :=
           Build_Wrapper
             (Typ    => Typ,
              Desig  => (if Present (Self_Typ)
                           and then Present (Incomplete_View (Self_Typ))
                         then Incomplete_View (Self_Typ) else Typ),
              Decl   => Decl,
              Loc    => Loc,
              Shared => Shared);

         if Pushed then
            Pop_Scope;
         end if;
      end if;

      if Present (Sub) and then Sub /= Typ then
         W := Make_Optional_Subtype (Sub, W);
      end if;

      Rewrite (Ind, New_Occurrence_Of (W, Loc));
   end Make_Null_Inclusion;

   -----------------------
   -- Make_Null_Or_Else --
   -----------------------

   function Make_Null_Or_Else
     (Ref  : Node_Id;
      Typ  : Entity_Id;
      Expr : Node_Id) return Node_Id
   is
      Loc : constant Source_Ptr := Sloc (Ref);

   begin
      return
        Make_Or_Else (Loc,
          Left_Opnd  =>
            (if Is_Inline_Optional (Typ)
             then Make_Op_Not (Loc, Right_Opnd => Make_Inline_Has (Ref))
             else Make_Op_Eq (Loc,
                    Left_Opnd  => Make_Component_Ref (Ref),
                    Right_Opnd => Make_Null (Loc))),
          Right_Opnd => Expr);
   end Make_Null_Or_Else;

   ---------------------------------
   -- Make_Optional_Equality_Call --
   ---------------------------------

   function Make_Optional_Equality_Call
     (W   : Entity_Id;
      Lhs : Node_Id;
      Rhs : Node_Id) return Node_Id
   is
   begin
      return
        Make_Function_Call (Sloc (Lhs),
          Name                   =>
            New_Occurrence_Of (Optional_Wrapper_Equality (W), Sloc (Lhs)),
          Parameter_Associations => New_List (Lhs, Rhs));
   end Make_Optional_Equality_Call;

   -----------------------------------
   -- Make_Optional_Invariant_Check --
   -----------------------------------

   function Make_Optional_Invariant_Check
     (Ref : Node_Id;
      Typ : Entity_Id) return Node_Id
   is
      Loc     : constant Source_Ptr := Sloc (Ref);
      T       : constant Entity_Id  := Invariant_Value_Type (Typ);
      Cond    : Node_Id;
      Nam     : Node_Id;
      Proc_Id : Entity_Id;
      Val     : Node_Id;

   begin
      --  T may be frozen after the type of the object. The invariants that it
      --  inherits are known since its declaration, but its procedure is then
      --  not declared yet.

      if Expander_Active and then not Inside_A_Generic then
         Declare_Invariant_Procedure (T);
      end if;

      Proc_Id := Invariant_Procedure (T);

      pragma Assert
        (Present (Proc_Id)
          or else not Expander_Active
          or else Inside_A_Generic);

      --  As for a component of type T, the procedure does not exist if the
      --  expander is not active, and has a null body if the invariants are
      --  ignored.

      if No (Proc_Id) or else Has_Null_Body (Proc_Id) then
         return Empty;
      end if;

      if Is_Inline_Optional (Typ) then
         Cond := Make_Inline_Has (New_Copy_Tree (Ref));
         Val  := Make_Inline_Value (Ref, Checked => False);

      else
         Cond :=
           Make_Op_Ne (Loc,
             Left_Opnd  => Make_Component_Ref (New_Copy_Tree (Ref)),
             Right_Opnd => Make_Null (Loc));
         Val  := Make_Designated_Ref (Ref);
      end if;

      --  The body may be analyzed out of the package where T is declared, when
      --  an object freezes the type, and the designated type and the type of
      --  the formal may then be different views of T.

      if Etype (First_Formal (Proc_Id)) /= Optional_Value_Type (Typ) then
         Val := Unchecked_Convert_To (Etype (First_Formal (Proc_Id)), Val);
      end if;

      --  Unlike a component of type T, an optional one does not freeze T: the
      --  type of the object may be frozen before T, for example by an object
      --  declaration. T is then frozen at its usual place, and not here: its
      --  freeze actions, and those of its invariant procedure, do not belong
      --  to this body.

      Nam := New_Occurrence_Of (Proc_Id, Loc);
      Set_Must_Not_Freeze (Nam);
      Set_Must_Not_Freeze (Val);

      return
        Make_If_Statement (Loc,
          Condition       => Cond,
          Then_Statements => New_List (
            Make_Procedure_Call_Statement (Loc,
              Name                   => Nam,
              Parameter_Associations => New_List (Val))));
   end Make_Optional_Invariant_Check;

   -------------------------------
   -- Make_Optional_Null_Checks --
   -------------------------------

   function Make_Optional_Null_Checks (Nam : Node_Id) return List_Id is
      Checks : constant List_Id := New_List;
      P      : Node_Id := Nam;
      Owner  : Node_Id;

   begin
      loop
         case Nkind (P) is
            when N_Indexed_Component
               | N_Selected_Component
               | N_Slice
            =>
               P := Prefix (P);

            when N_Qualified_Expression
               | N_Type_Conversion
               | N_Unchecked_Type_Conversion
            =>
               P := Expression (P);

            when N_Explicit_Dereference =>
               Owner := Optional_Deref_Owner (P);
               exit when No (Owner);

               --  Generate:
               --    [constraint_error when Owner._p = null]

               if not Access_Checks_Suppressed
                        (Optional_Access_Type (Etype (Owner)))
               then
                  Prepend_To (Checks,
                    Make_Raise_Constraint_Error (Sloc (P),
                      Condition =>
                        Make_Op_Eq (Sloc (P),
                          Left_Opnd  =>
                            Make_Component_Ref (New_Copy_Tree (Owner)),
                          Right_Opnd => Make_Null (Sloc (P))),
                      Reason    => CE_Access_Check_Failed));
               end if;

               P := Owner;

            when others =>
               exit;
         end case;
      end loop;

      return Checks;
   end Make_Optional_Null_Checks;

   ----------------------------------
   -- Make_Optional_Predicate_Test --
   ----------------------------------

   function Make_Optional_Predicate_Test
     (Ref : Node_Id;
      Typ : Entity_Id) return Node_Id
   is
   begin
      --  There are no predicate functions in a template

      if not Has_Predicates (Typ) or else Inside_A_Generic then
         return Empty;
      end if;

      return
        Make_Predicate_Call (Typ, New_Copy_Tree (Ref), Static_Mem => True);
   end Make_Optional_Predicate_Test;

   ---------------------------
   -- Make_Optional_Subtype --
   ---------------------------

   function Make_Optional_Subtype (S, W : Entity_Id) return Entity_Id is
      Sub : Entity_Id := Optional_Wrapper (S);

   begin
      --  The cached subtype is not used if W is not the same wrapper (see
      --  Existing_Wrapper).

      if Present (Sub)
        and then Base_Type (Sub) = W
        and then Optional_Scalar_Subtype (Sub) = S
      then
         return Sub;
      end if;

      Sub := Make_Temporary (Sloc (S), 'T');

      --  As in Sem_Ch3.Analyze_Subtype_Declaration for "subtype Sub is W".
      --  The scope is that of S: null or S is a type of a template if S is.

      Mutate_Ekind (Sub, E_Record_Subtype);
      Reinit_Size_Align              (Sub);
      Set_Is_Internal                (Sub);
      Set_Is_Itype                   (Sub);
      Set_Associated_Node_For_Itype
        (Sub, (if Is_Itype (S)
               then Associated_Node_For_Itype (S)
               else Parent (S)));
      Set_Scope                      (Sub, Scope (S));
      Set_Etype                      (Sub, W);
      Set_Convention                 (Sub, Convention (W));
      Set_Cloned_Subtype             (Sub, W);
      Set_First_Entity               (Sub, First_Entity (W));
      Set_Last_Entity                (Sub, Last_Entity (W));
      Set_Is_Constrained             (Sub, Is_Constrained (W));
      Set_Optional_Scalar_Subtype    (Sub, S);

      --  No delayed freezing: for the back end, a use of Sub is a use of W,
      --  and a freeze node of Sub could come after a use, Sub having been
      --  made in another scope than that of S (in an instance, for example).

      --  Its name is unique and denotes it (see Process_Null_Inclusion)

      Set_Name_Entity_Id (Chars (Sub), Sub);

      Set_Optional_Wrapper (S, Sub);
      return Sub;
   end Make_Optional_Subtype;

   ----------------------------------
   -- Make_Optional_Subtype_Checks --
   ----------------------------------

   function Make_Optional_Subtype_Checks
     (Ref       : Node_Id;
      Typ       : Entity_Id;
      Predicate : Boolean := True) return List_Id
   is
      Checks : constant List_Id    := New_List;
      Loc    : constant Source_Ptr := Sloc (Ref);
      S      : constant Entity_Id  := Optional_Scalar_Subtype (Typ);

      function Bound (Name : Name_Id) return Node_Id is
        (Make_Attribute_Reference (Loc,
           Prefix         => New_Occurrence_Of (S, Loc),
           Attribute_Name => Name));
      --  S'First or S'Last

      Val : Node_Id;

   begin
      if No (S) then
         return Checks;
      end if;

      --  Generate:
      --    [constraint_error when Ref._h
      --                       and then Ref._v not in S'First .. S'Last]

      --  This is a membership test in a range and not in S, which would also
      --  evaluate the predicate.

      if Range_Check_Needed (Typ) then
         Append_To (Checks,
           Make_Raise_Constraint_Error (Loc,
             Condition =>
               Make_And_Then (Loc,
                 Left_Opnd  => Make_Inline_Has (New_Copy_Tree (Ref)),
                 Right_Opnd =>
                   Make_Not_In (Loc,
                     Left_Opnd  =>
                       Make_Inline_Value
                         (New_Copy_Tree (Ref), Checked => False),
                     Right_Opnd =>
                       Make_Range (Loc,
                         Low_Bound  => Bound (Name_First),
                         High_Bound => Bound (Name_Last)))),
             Reason    => CE_Range_Check_Failed));
      end if;

      --  Generate:
      --    if Ref._h then
      --       pragma Check (Predicate, SPredicate (S (Ref._v)));
      --    end if;

      if Predicate and then Predicate_Enabled (S) then
         Val := Make_Inline_Value (New_Copy_Tree (Ref), Checked => False);
         Preserve_Comes_From_Source (Val, Ref);
         Append_To (Checks,
           Make_If_Statement (Loc,
             Condition       => Make_Inline_Has (New_Copy_Tree (Ref)),
             Then_Statements => New_List (Make_Predicate_Check (S, Val))));
      end if;

      return Checks;
   end Make_Optional_Subtype_Checks;

   ---------------------------------
   -- Make_Optional_Subtype_Valid --
   ---------------------------------

   function Make_Optional_Subtype_Valid
     (Pref : Node_Id;
      Typ  : Entity_Id) return Node_Id
   is
      Loc  : constant Source_Ptr := Sloc (Pref);
      Pred : Node_Id;
      Test : Node_Id;

   begin
      Capture_Optional_Operand (Pref);

      Test :=
        Make_Or_Else (Loc,
          Left_Opnd  =>
            Make_Op_Not (Loc,
              Right_Opnd => Make_Inline_Has (New_Copy_Tree (Pref))),
          Right_Opnd =>
            Make_And_Then (Loc,
              Left_Opnd  =>
                Make_Attribute_Reference (Loc,
                  Prefix         =>
                    Make_Inline_Value
                      (New_Copy_Tree (Pref), Checked => False),
                  Attribute_Name => Name_Valid),
              Right_Opnd =>
                Make_In (Loc,
                  Left_Opnd  =>
                    Make_Inline_Value
                      (New_Copy_Tree (Pref), Checked => False),
                  Right_Opnd =>
                    New_Occurrence_Of (Optional_Value_Subtype (Typ), Loc))));

      Pred := Make_Optional_Predicate_Test (Pref, Typ);

      if Present (Pred) then
         Test :=
           Make_And_Then (Loc,
             Left_Opnd  => Test,
             Right_Opnd => Pred);
      end if;

      return Test;
   end Make_Optional_Subtype_Valid;

   ------------------------
   -- Make_Release_Check --
   ------------------------

   function Make_Release_Check (Ptr : Node_Id) return Node_Id is
      Loc : constant Source_Ptr := Sloc (Ptr);

   begin
      --  Generate:
      --    if Pins_In_Use /= 0 and then Ptr /= null then
      --       Check_Release (Ptr.all'Address);
      --    end if;

      return
        Make_If_Statement (Loc,
          Condition       =>
            Make_And_Then (Loc,
              Left_Opnd  =>
                Make_Op_Ne (Loc,
                  Left_Opnd  => New_Occurrence_Of (RTE (RE_Pins_In_Use), Loc),
                  Right_Opnd => Make_Integer_Literal (Loc, 0)),
              Right_Opnd =>
                Make_Op_Ne (Loc,
                  Left_Opnd  => New_Copy_Tree (Ptr),
                  Right_Opnd => Make_Null (Loc))),
          Then_Statements => New_List (
            Make_Procedure_Call_Statement (Loc,
              Name                   =>
                New_Occurrence_Of (RTE (RE_Check_Release), Loc),
              Parameter_Associations => New_List (
                Make_Block_Address (Ptr)))));
   end Make_Release_Check;

   ---------------------------
   -- Make_Unpin_Statements --
   ---------------------------

   function Make_Unpin_Statements
     (Slot : Entity_Id;
      Ptr  : Entity_Id) return List_Id
   is
      Loc : constant Source_Ptr := Sloc (Slot);

   begin
      --  Generate:
      --    if Slot /= null then
      --       if Unpin (Slot.all'Address) then
      --          TNID (Slot);
      --       end if;
      --       Slot := null;
      --    end if;

      return New_List (
        Make_If_Statement (Loc,
          Condition       =>
            Make_Op_Ne (Loc,
              Left_Opnd  => New_Occurrence_Of (Slot, Loc),
              Right_Opnd => Make_Null (Loc)),
          Then_Statements => New_List (
            Make_If_Statement (Loc,
              Condition       =>
                Make_Function_Call (Loc,
                  Name                   =>
                    New_Occurrence_Of (RTE (RE_Unpin), Loc),
                  Parameter_Associations => New_List (
                    Make_Block_Address (New_Occurrence_Of (Slot, Loc)))),
              Then_Statements => New_List (
                Make_Procedure_Call_Statement (Loc,
                  Name                   =>
                    New_Occurrence_Of (Optional_Wrapper_Release (Ptr), Loc),
                  Parameter_Associations => New_List (
                    New_Occurrence_Of (Slot, Loc))))),
            Make_Assignment_Statement (Loc,
              Name       => New_Occurrence_Of (Slot, Loc),
              Expression => Make_Null (Loc)))));
   end Make_Unpin_Statements;

   -------------------------
   -- Make_Value_Equality --
   -------------------------

   function Make_Value_Equality
     (Typ       : Entity_Id;
      Lhs, Rhs  : Node_Id;
      Primitive : Boolean) return Node_Id
   is
      Result : Node_Id := Empty;

   begin
      if Primitive then
         Result := Build_Eq_Call (Typ, Sloc (Lhs), Lhs, Rhs);
      end if;

      if No (Result) then
         Result := Make_Op_Eq (Sloc (Lhs), Lhs, Rhs);
      end if;

      return Result;
   end Make_Value_Equality;

   ------------------------
   -- Make_Variant_Check --
   ------------------------

   function Make_Variant_Check (Sel : Node_Id) return Node_Id is
      Loc       : constant Source_Ptr := Sloc (Sel);
      Pref      : constant Node_Id    := Prefix (Sel);
      Orig_Comp : constant Entity_Id  :=
        Original_Record_Component (Entity (Selector_Name (Sel)));
      Discr_Fct : constant Entity_Id  :=
        Discriminant_Checking_Func (Orig_Comp);
      Args       : constant List_Id := New_List;
      Discr      : Entity_Id;
      Formal     : Entity_Id;
      Pref_Type  : Entity_Id := Etype (Pref);
      Real_Discr : Entity_Id;
      Scomp      : Node_Id;

   begin
      --  As in Checks.Generate_Discriminant_Check

      if Is_Tagged_Type (Scope (Orig_Comp)) then
         Pref_Type := Scope (Orig_Comp);

      elsif Is_Derived_Type (Pref_Type)
        and then Number_Discriminants (Pref_Type) /=
                 Number_Discriminants (Etype (Base_Type (Pref_Type)))
      then
         Pref_Type := Etype (Base_Type (Pref_Type));
      end if;

      Formal := First_Formal (Discr_Fct);
      Discr  := First_Discriminant (Pref_Type);
      while Present (Discr) loop
         if Present (Corresponding_Discriminant (Discr))
           and then Ekind (Pref_Type) = E_Record_Type
           and then Present (Parent_Subtype (Pref_Type))
         then
            Real_Discr := Corresponding_Discriminant (Discr);
         else
            Real_Discr := Discr;
         end if;

         Scomp :=
           Make_Selected_Component (Loc,
             Prefix        =>
               Unchecked_Convert_To (Pref_Type, New_Copy_Tree (Pref)),
             Selector_Name => New_Occurrence_Of (Real_Discr, Loc));
         Set_Etype (Scomp, Etype (Real_Discr));
         Set_Analyzed (Scomp, True);
         Append_To (Args, Convert_To (Etype (Formal), Scomp));

         Next_Formal_With_Extras (Formal);
         Next_Discriminant (Discr);
      end loop;

      return
        Make_Raise_Constraint_Error (Loc,
          Condition =>
            Make_Function_Call (Loc,
              Name                   => New_Occurrence_Of (Discr_Fct, Loc),
              Parameter_Associations => Args),
          Reason    => CE_Discriminant_Check_Failed);
   end Make_Variant_Check;

   ---------------------------
   -- Make_Variant_Rechecks --
   ---------------------------

   function Make_Variant_Rechecks (Ptr : Node_Id) return List_Id is
      Result : constant List_Id := New_List;
      Q      : Node_Id := Ptr;
   begin
      loop
         case Nkind (Q) is
            when N_Selected_Component =>
               if Needs_Variant_Recheck (Q) then
                  if not Is_Reevaluable (Prefix (Q)) then
                     return No_List;
                  end if;

                  Prepend_To (Result, Make_Variant_Check (Q));
               end if;

               Q := Prefix (Q);

            when N_Indexed_Component
               | N_Slice
            =>
               Q := Prefix (Q);

            when N_Qualified_Expression
               | N_Type_Conversion
               | N_Unchecked_Type_Conversion
            =>
               Q := Expression (Q);

            when others =>
               exit;
         end case;
      end loop;

      return Result;
   end Make_Variant_Rechecks;

   -------------------------
   -- Make_Wrapper_Bodies --
   -------------------------

   function Make_Wrapper_Bodies (W : Entity_Id) return List_Id is
      Loc    : constant Source_Ptr := Sloc (W);
      Adj_Id : constant Entity_Id  := Optional_Wrapper_Adjust (W);
      Comp   : constant Entity_Id  := First_Component (W);
      Fin_Id : constant Entity_Id  := Optional_Wrapper_Finalize (W);
      Ptr    : constant Entity_Id  := Optional_Access_Type (W);
      Rel_Id : constant Entity_Id  := Optional_Wrapper_Release (W);
      Typ    : constant Entity_Id  := Optional_Designated_Type (W);

      Checked : constant Boolean := Present (Rel_Id);
      --  True if the interference check is generated in the bodies: the
      --  release check of Finalize, and the pins of Adjust and of the
      --  equality function when the designated type reaches user code.
      --  This is always the case (every wrapper has a release procedure,
      --  whatever the state of the check, see Build_Wrapper).

      function Comp_Ref (Nam : Name_Id := Name_V) return Node_Id;
      --  Build a reference to Nam._p, Nam being the name of a formal of the
      --  generated subprograms (V for Adjust and Finalize, L or R for the
      --  equality function).

      procedure Gen_Child_Pins
        (C_Typ    : Entity_Id;
         Full_Ref : Node_Id;
         Decls    : List_Id;
         Pins     : List_Id;
         Unpins   : List_Id);
      --  Ref is a name of type C_Typ that denotes a part of the value being
      --  copied by Adjust. Append to Pins the statements that pin each block
      --  owned directly by Ref (designated by an optional subcomponent of Ref
      --  that is not inside another block), to Decls the declarations of the
      --  objects that record them, and to Unpins the statements that remove
      --  the pins.

      function Gen_Group_Pins (C_Typ : Entity_Id; Ref : Node_Id)
        return List_Id;
      --  Return the statements that pin, on the group stack of the task (see
      --  System.Optional_Pins.Pin_Group), each block owned directly by Ref, a
      --  name of type C_Typ

      function Make_Body
        (Proc_Id : Entity_Id;
         Decls   : List_Id;
         Stmts   : List_Id) return Node_Id;
      --  Build the body of subprogram Proc_Id and link it with its spec

      Uses_Group : Boolean := False;
      --  Set by Gen_Child_Pins when it uses the group stack

      function Make_Pinned_Block
        (Stmts   : List_Id;
         Cleanup : List_Id) return Node_Id;
      --  Return a block statement that executes Stmts, with Cleanup as its
      --  cleanup actions (also executed if Stmts propagate an exception)

      function Make_Pin_Call (Ptr_Ref : Node_Id) return Node_Id;
      --  Return the call Pin (Ptr_Ref.all'Address)

      --------------
      -- Comp_Ref --
      --------------

      function Comp_Ref (Nam : Name_Id := Name_V) return Node_Id is
      begin
         return
           Make_Selected_Component (Loc,
             Prefix        => Make_Identifier (Loc, Nam),
             Selector_Name => New_Occurrence_Of (Comp, Loc));
      end Comp_Ref;

      --------------------
      -- Gen_Child_Pins --
      --------------------

      procedure Gen_Child_Pins
        (C_Typ    : Entity_Id;
         Full_Ref : Node_Id;
         Decls    : List_Id;
         Pins     : List_Id;
         Unpins   : List_Id)
      is
         function Ref return Node_Id;
         --  Full_Ref, converted to the full view of C_Typ if it is a private
         --  type (whose components are selected)

         procedure Gen_Component_List (CL : Node_Id; Pins : List_Id);
         --  Process the components of record component list CL, appending
         --  their pin statements to Pins

         ------------------------
         -- Gen_Component_List --
         ------------------------

         procedure Gen_Component_List (CL : Node_Id; Pins : List_Id) is
            Alts : List_Id;
            Item : Node_Id;
            Var  : Node_Id;
            Vrt  : Node_Id;

         begin
            Item := First_Non_Pragma (Component_Items (CL));
            while Present (Item) loop
               if Nkind (Item) = N_Component_Declaration then
                  Gen_Child_Pins
                    (C_Typ    => Etype (Defining_Identifier (Item)),
                     Full_Ref =>
                       Make_Selected_Component (Loc,
                         Prefix        => New_Copy_Tree (Ref),
                         Selector_Name =>
                           Make_Identifier (Loc,
                             Chars (Defining_Identifier (Item)))),
                     Decls    => Decls,
                     Pins     => Pins,
                     Unpins   => Unpins);
               end if;

               Next_Non_Pragma (Item);
            end loop;

            --  Generate:
            --    case Ref.Disc is
            --       when <choices> => <pins of the variant>
            --       ...
            --    end case;

            Vrt := Variant_Part (CL);

            if Present (Vrt) then
               Alts := New_List;
               Var  := First_Non_Pragma (Variants (Vrt));
               while Present (Var) loop
                  declare
                     Var_Pins : constant List_Id := New_List;
                  begin
                     Gen_Component_List (Component_List (Var), Var_Pins);

                     if Is_Empty_List (Var_Pins) then
                        Append_To (Var_Pins, Make_Null_Statement (Loc));
                     end if;

                     Append_To (Alts,
                       Make_Case_Statement_Alternative (Loc,
                         Discrete_Choices =>
                           New_Copy_List_Tree (Discrete_Choices (Var)),
                         Statements       => Var_Pins));
                  end;

                  Next_Non_Pragma (Var);
               end loop;

               Append_To (Pins,
                 Make_Case_Statement (Loc,
                   Expression   =>
                     Make_Selected_Component (Loc,
                       Prefix        => New_Copy_Tree (Ref),
                       Selector_Name =>
                         Make_Identifier (Loc, Chars (Name (Vrt)))),
                   Alternatives => Alts));
            end if;
         end Gen_Component_List;

         ---------
         -- Ref --
         ---------

         function Ref return Node_Id is
            U : constant Entity_Id := Underlying_Type (C_Typ);
         begin
            if Present (U) and then U /= C_Typ and then Is_Private_Type (C_Typ)
            then
               return Unchecked_Convert_To (U, New_Copy_Tree (Full_Ref));
            else
               return Full_Ref;
            end if;
         end Ref;

         --  Local variables

         U    : constant Entity_Id := Underlying_Type (C_Typ);
         Decl : Node_Id;
         Def  : Node_Id;

      --  Start of processing for Gen_Child_Pins

      begin
         if No (U) then
            return;

         --  Generate:
         --    C : TNIR := null;                         --  Decls
         --    if Ref._p /= null then                    --  Pins
         --       Pin (Ref._p.all'Address);
         --       C := Ref._p;
         --    end if;
         --    <unpin C>                                 --  Unpins

         --  The slot is set after the pin, so that the cleanup removes only
         --  the pins that have been taken (Pin may raise Storage_Error).

         elsif Is_Optional_Wrapper (U) then
            if No (Optional_Wrapper_Release (Optional_Access_Type (U))) then
               return;
            end if;

            declare
               C     : constant Entity_Id := Make_Temporary (Loc, 'C');
               C_Ptr : constant Entity_Id := Optional_Access_Type (U);

               function Ptr_Ref return Node_Id is
                 (Make_Selected_Component (Loc,
                    Prefix        => New_Copy_Tree (Ref),
                    Selector_Name =>
                      Make_Identifier (Loc, Wrapper_Component_Name)));
               --  Ref._p

            begin
               Append_To (Decls,
                 Make_Object_Declaration (Loc,
                   Defining_Identifier => C,
                   Object_Definition   => New_Occurrence_Of (C_Ptr, Loc),
                   Expression          => Make_Null (Loc)));

               Append_To (Pins,
                 Make_If_Statement (Loc,
                   Condition       =>
                     Make_Op_Ne (Loc,
                       Left_Opnd  => Ptr_Ref,
                       Right_Opnd => Make_Null (Loc)),
                   Then_Statements => New_List (
                     Make_Pin_Call (Ptr_Ref),
                     Make_Assignment_Statement (Loc,
                       Name       => New_Occurrence_Of (C, Loc),
                       Expression => Ptr_Ref))));

               Append_List_To (Unpins, Make_Unpin_Statements (C, C_Ptr));
            end;

         elsif not Has_Optional_Component (Base_Type (U)) then
            return;

         --  A record type: its components, including those of its variant
         --  part, found in the declaration of the type (or of its parent for
         --  a derived type without a record definition).

         elsif Is_Record_Type (U) then
            Decl := Parent (Base_Type (U));

            while Nkind (Decl) = N_Full_Type_Declaration
              and then Nkind (Type_Definition (Decl)) =
                         N_Derived_Type_Definition
              and then No (Record_Extension_Part (Type_Definition (Decl)))
            loop
               Decl :=
                 Parent (Base_Type (Etype (Defining_Identifier (Decl))));
            end loop;

            if Nkind (Decl) = N_Full_Type_Declaration
              and then Nkind (Type_Definition (Decl)) = N_Record_Definition
              and then Present (Component_List (Type_Definition (Decl)))
            then
               Gen_Component_List
                 (Component_List (Type_Definition (Decl)), Pins);
            end if;

         --  An array type whose components are optional: the pointers are
         --  recorded in a local array with the same bounds. Generate:
         --    A : array (Ref'Range (1), ...) of TNIR := (others => null);
         --    for J1 in Ref'Range (1) loop ...
         --       if Ref (J1, ...)._p /= null then
         --          Pin (Ref (J1, ...)._p.all'Address);
         --          A (J1, ...) := Ref (J1, ...)._p;
         --       end if;
         --    end loop;
         --  and the same loops with <unpin A (J1, ...)>.

         elsif Is_Array_Type (U)
           and then Is_Optional_Wrapper (Underlying_Type (Component_Type (U)))
         then
            if No (Optional_Wrapper_Release
                     (Optional_Access_Type
                        (Underlying_Type (Component_Type (U)))))
            then
               return;
            end if;

            declare
               A      : constant Entity_Id := Make_Temporary (Loc, 'C');
               C_Ptr  : constant Entity_Id :=
                 Optional_Access_Type (Underlying_Type (Component_Type (U)));
               Dims   : constant Pos       := Number_Dimensions (U);
               Ranges : constant List_Id   := New_List;
               Idx    : array (1 .. Dims) of Name_Id;
               Pin_S  : List_Id;
               Unp_S  : List_Id;
               E_Ref  : Node_Id;
               Elm    : Node_Id;

               function Loop_Over
                 (Dim   : Pos;
                  Stmts : List_Id) return List_Id;
               --  Return a loop over dimension Dim of A executing Stmts

               ---------------
               -- Loop_Over --
               ---------------

               function Loop_Over
                 (Dim   : Pos;
                  Stmts : List_Id) return List_Id
               is
               begin
                  return New_List (
                    Make_Loop_Statement (Loc,
                      Iteration_Scheme =>
                        Make_Iteration_Scheme (Loc,
                          Loop_Parameter_Specification =>
                            Make_Loop_Parameter_Specification (Loc,
                              Defining_Identifier         =>
                                Make_Defining_Identifier (Loc, Idx (Dim)),
                              Discrete_Subtype_Definition =>
                                Make_Attribute_Reference (Loc,
                                  Prefix         =>
                                    New_Occurrence_Of (A, Loc),
                                  Attribute_Name => Name_Range,
                                  Expressions    => New_List (
                                    Make_Integer_Literal (Loc, Dim))))),
                      Statements       => Stmts,
                      End_Label        => Empty));
               end Loop_Over;

            begin
               for Dim in 1 .. Dims loop
                  Append_To (Ranges,
                    Make_Attribute_Reference (Loc,
                      Prefix         => New_Copy_Tree (Ref),
                      Attribute_Name => Name_Range,
                      Expressions    => New_List (
                        Make_Integer_Literal (Loc, Dim))));
                  Idx (Dim) := New_Internal_Name ('J');
               end loop;

               Append_To (Decls,
                 Make_Object_Declaration (Loc,
                   Defining_Identifier => A,
                   Object_Definition   =>
                     Make_Constrained_Array_Definition (Loc,
                       Discrete_Subtype_Definitions => Ranges,
                       Component_Definition         =>
                         Make_Component_Definition (Loc,
                           Aliased_Present    => False,
                           Subtype_Indication =>
                             New_Occurrence_Of (C_Ptr, Loc))),
                   Expression          =>
                     Make_Aggregate (Loc,
                       Component_Associations => New_List (
                         Make_Component_Association (Loc,
                           Choices    => New_List (Make_Others_Choice (Loc)),
                           Expression => Make_Null (Loc))))));

               --  The element of A and of Ref for the loop indexes

               E_Ref := Make_Indexed_Component (Loc,
                 Prefix      => New_Copy_Tree (Ref),
                 Expressions => New_List);
               Elm := Make_Indexed_Component (Loc,
                 Prefix      => New_Occurrence_Of (A, Loc),
                 Expressions => New_List);

               --  The loop parameters are referenced by name, since each of
               --  the two loops declares its own.

               for Dim in 1 .. Dims loop
                  Append_To (Expressions (E_Ref),
                    Make_Identifier (Loc, Idx (Dim)));
                  Append_To (Expressions (Elm),
                    Make_Identifier (Loc, Idx (Dim)));
               end loop;

               --  As above, the element of A is set after the pin

               Pin_S := New_List (
                 Make_If_Statement (Loc,
                   Condition       =>
                     Make_Op_Ne (Loc,
                       Left_Opnd  =>
                         Make_Selected_Component (Loc,
                           Prefix        => New_Copy_Tree (E_Ref),
                           Selector_Name =>
                             Make_Identifier (Loc, Wrapper_Component_Name)),
                       Right_Opnd => Make_Null (Loc)),
                   Then_Statements => New_List (
                     Make_Pin_Call
                       (Make_Selected_Component (Loc,
                          Prefix        => New_Copy_Tree (E_Ref),
                          Selector_Name =>
                            Make_Identifier (Loc, Wrapper_Component_Name))),
                     Make_Assignment_Statement (Loc,
                       Name       => New_Copy_Tree (Elm),
                       Expression =>
                         Make_Selected_Component (Loc,
                           Prefix        => E_Ref,
                           Selector_Name =>
                             Make_Identifier
                               (Loc, Wrapper_Component_Name))))));

               --  Generate the unpin statements of an element of A (A is not
               --  an entity name, so they are built here):
               --    if A (J) /= null then
               --       if Unpin (A (J).all'Address) then TNID (A (J)); end if;
               --    end if;

               Unp_S := New_List (
                 Make_If_Statement (Loc,
                   Condition       =>
                     Make_Op_Ne (Loc,
                       Left_Opnd  => New_Copy_Tree (Elm),
                       Right_Opnd => Make_Null (Loc)),
                   Then_Statements => New_List (
                     Make_If_Statement (Loc,
                       Condition       =>
                         Make_Function_Call (Loc,
                           Name                   =>
                             New_Occurrence_Of (RTE (RE_Unpin), Loc),
                           Parameter_Associations => New_List (
                             Make_Block_Address (New_Copy_Tree (Elm)))),
                       Then_Statements => New_List (
                         Make_Procedure_Call_Statement (Loc,
                           Name                   =>
                             New_Occurrence_Of
                               (Optional_Wrapper_Release (C_Ptr), Loc),
                           Parameter_Associations => New_List (
                             New_Copy_Tree (Elm))))))));

               --  Wrap the statements in the loops, innermost last index

               for Dim in reverse 1 .. Dims loop
                  Pin_S := Loop_Over (Dim, Pin_S);
                  Unp_S := Loop_Over (Dim, Unp_S);
               end loop;

               Append_List_To (Pins, Pin_S);
               Append_List_To (Unpins, Unp_S);
            end;

         --  An array type whose components are composite with optional
         --  parts: the number of blocks is not known statically, they are
         --  pinned on the group stack of the task (see Gen_Group_Pins).

         else
            Append_List_To (Pins, Gen_Group_Pins (U, Ref));
            Uses_Group := True;
         end if;
      end Gen_Child_Pins;

      --------------------
      -- Gen_Group_Pins --
      --------------------

      function Gen_Group_Pins (C_Typ : Entity_Id; Ref : Node_Id)
        return List_Id
      is
      begin
         return Make_Group_Pins (C_Typ, Ref, Loc);
      end Gen_Group_Pins;

      ---------------
      -- Make_Body --
      ---------------

      function Make_Body
        (Proc_Id : Entity_Id;
         Decls   : List_Id;
         Stmts   : List_Id) return Node_Id
      is
         Proc_Body : constant Node_Id :=
           Make_Subprogram_Body (Loc,
             Specification              =>
               Copy_Subprogram_Spec (Parent (Proc_Id)),
             Declarations               => Decls,
             Handled_Statement_Sequence =>
               Make_Handled_Sequence_Of_Statements (Loc,
                 Statements => Stmts));

      begin
         --  Link spec and body, also to record that the body has been built

         Set_Corresponding_Spec (Proc_Body, Proc_Id);
         Set_Corresponding_Body
           (Unit_Declaration_Node (Proc_Id), Defining_Entity (Proc_Body));

         return Proc_Body;
      end Make_Body;

      -------------------
      -- Make_Pin_Call --
      -------------------

      function Make_Pin_Call (Ptr_Ref : Node_Id) return Node_Id is
      begin
         return
           Make_Procedure_Call_Statement (Loc,
             Name                   => New_Occurrence_Of (RTE (RE_Pin), Loc),
             Parameter_Associations => New_List (
               Make_Block_Address (Ptr_Ref)));
      end Make_Pin_Call;

      -----------------------
      -- Make_Pinned_Block --
      -----------------------

      function Make_Pinned_Block
        (Stmts   : List_Id;
         Cleanup : List_Id) return Node_Id
      is
         Blk : constant Node_Id :=
           Make_Block_Statement (Loc,
             Declarations               => New_List,
             Handled_Statement_Sequence =>
               Make_Handled_Sequence_Of_Statements (Loc,
                 Statements => Stmts));
      begin
         Set_Cleanup_Actions (Blk, Cleanup);
         return Blk;
      end Make_Pinned_Block;

      --  Local variables

      Eq_Id      : constant Entity_Id := Optional_Wrapper_Equality (W);
      Bodies     : constant List_Id   := New_List;
      Adj_Decls  : List_Id;
      Adj_Stmts  : List_Id;
      Eq_Expr    : Node_Id := Empty;
      Eq_Stmts   : List_Id;
      Fin_Call   : Node_Id;
      Obj_Ref    : Node_Id;
      Old_Ptr    : constant Entity_Id := Make_Temporary (Loc, 'P');
      Rel_Stmts  : constant List_Id   := New_List;
      Src        : constant Entity_Id := Make_Temporary (Loc, 'S');
      Then_Stmts : constant List_Id   := New_List;

   --  Start of processing for Make_Wrapper_Bodies

   begin
      --  Generate:
      --    procedure TNIA (V : in out TNI) is
      --       Src : constant TNIR := V._p;
      --    begin
      --       V._p := null;
      --       if Src /= null then
      --          V._p := new T'(Src.all);
      --       end if;
      --    end TNIA;

      --  The component is set to null before the copy is made, so that if
      --  the copy fails, V does not designate the object of the source, which
      --  would then have two owners.

      Adj_Decls := New_List (
        Make_Object_Declaration (Loc,
          Defining_Identifier => Src,
          Constant_Present    => True,
          Object_Definition   => New_Occurrence_Of (Ptr, Loc),
          Expression          => Comp_Ref));

      Adj_Stmts := New_List (
        Make_Assignment_Statement (Loc,
          Name       => Comp_Ref,
          Expression =>
            Make_Allocator (Loc,
              Expression =>
                Make_Qualified_Expression (Loc,
                  Subtype_Mark => New_Occurrence_Of (Typ, Loc),
                  Expression   =>
                    Make_Explicit_Dereference (Loc,
                      Prefix => New_Occurrence_Of (Src, Loc))))));

      --  Interference check: if the copy may execute a user-defined Adjust,
      --  the source and the blocks it owns directly are pinned during the
      --  copy (the bitwise copy of Src.all holds their addresses until their
      --  own Adjust copies them, and the user code could release them). The
      --  deeper blocks are read after the user code of their level has run.
      --  Generate:

      --       if Src /= null then
      --          declare
      --             S  : TNIR := null;
      --             C1 : TNIR1 := null;
      --             ...
      --          begin
      --             begin
      --                Pin (Src.all'Address);
      --                S := Src;
      --                if Src.all.Comp1._p /= null then
      --                   Pin (Src.all.Comp1._p.all'Address);
      --                   C1 := Src.all.Comp1._p;
      --                end if;
      --                ...
      --                V._p := new T'(Src.all);
      --             at end
      --                <unpin C1>; ...
      --                <unpin S>;
      --             end;
      --          end;
      --       end if;

      --  All the pins are taken in the block whose cleanup removes them, and
      --  a slot is set after its pin: if Pin raises Storage_Error (the table
      --  cannot grow), the pins already taken are removed, and no other.

      if Checked and then Type_May_Run_User_Code (Typ, Copy_Op) then
         declare
            Pin_Decls : constant List_Id := New_List;
            Pins      : constant List_Id := New_List;
            Unpins    : constant List_Id := New_List;

         begin
            Gen_Child_Pins
              (C_Typ    => Typ,
               Full_Ref =>
                 Make_Explicit_Dereference (Loc,
                   Prefix => New_Occurrence_Of (Src, Loc)),
               Decls    => Pin_Decls,
               Pins     => Pins,
               Unpins   => Unpins);

            --  Generate:
            --    Mark : constant Natural := Group_Mark;   --  first
            --    ...
            --    Unpin_Group (Mark);                       --  in the cleanup

            if Uses_Group then
               declare
                  Mark : constant Entity_Id := Make_Temporary (Loc, 'M');
               begin
                  Prepend_To (Pin_Decls,
                    Make_Object_Declaration (Loc,
                      Defining_Identifier => Mark,
                      Constant_Present    => True,
                      Object_Definition   =>
                        New_Occurrence_Of (Standard_Natural, Loc),
                      Expression          =>
                        Make_Function_Call (Loc,
                          Name =>
                            New_Occurrence_Of (RTE (RE_Group_Mark), Loc))));
                  Prepend_To (Unpins,
                    Make_Procedure_Call_Statement (Loc,
                      Name                   =>
                        New_Occurrence_Of (RTE (RE_Unpin_Group), Loc),
                      Parameter_Associations => New_List (
                        New_Occurrence_Of (Mark, Loc))));
               end;
            end if;

            declare
               S : constant Entity_Id := Make_Temporary (Loc, 'S');
            begin
               Prepend_To (Pin_Decls,
                 Make_Object_Declaration (Loc,
                   Defining_Identifier => S,
                   Object_Definition   => New_Occurrence_Of (Ptr, Loc),
                   Expression          => Make_Null (Loc)));

               Prepend_To (Pins,
                 Make_Assignment_Statement (Loc,
                   Name       => New_Occurrence_Of (S, Loc),
                   Expression => New_Occurrence_Of (Src, Loc)));
               Prepend_To (Pins,
                 Make_Pin_Call (New_Occurrence_Of (Src, Loc)));

               Append_List_To (Unpins, Make_Unpin_Statements (S, Ptr));
            end;

            Append_List_To (Pins, Adj_Stmts);

            Adj_Stmts := New_List (
              Make_Block_Statement (Loc,
                Declarations               => Pin_Decls,
                Handled_Statement_Sequence =>
                  Make_Handled_Sequence_Of_Statements (Loc,
                    Statements => New_List (
                      Make_Pinned_Block (Pins, Unpins)))));
         end;
      end if;

      Append_To (Bodies,
        Make_Body (Adj_Id,
          Decls => Adj_Decls,
          Stmts => New_List (
            Make_Assignment_Statement (Loc,
              Name       => Comp_Ref,
              Expression => Make_Null (Loc)),
            Make_If_Statement (Loc,
              Condition       =>
                Make_Op_Ne (Loc,
                  Left_Opnd  => New_Occurrence_Of (Src, Loc),
                  Right_Opnd => Make_Null (Loc)),
              Then_Statements => Adj_Stmts))));

      --  Generate:
      --    procedure TNIF (V : in out TNI) is
      --       Old : constant TNIR := V._p;
      --    begin
      --       V._p := null;
      --       if Old /= null then
      --          if Pins_In_Use /= 0
      --            and then Detach (Old.all'Address)
      --          then
      --             Raise_In_Use;
      --          end if;
      --          [Deep_]Finalize (Old.all);
      --          free Old;
      --       end if;
      --    end TNIF;

      --  This is what Expand_Unc_Deallocation generates, without the parts
      --  for tagged and concurrent types and for storage pools (the access
      --  type always uses the standard storage pool, whatever the pragma
      --  Default_Storage_Pool, see Freeze.Freeze_Entity), and without the
      --  exception and abort handling, which is done by the callers of
      --  Finalize. The access type has no finalization collection, so there
      --  is nothing to detach.

      --  Interference check: this is the implicit release of the value
      --  (finalization of the object, of an enclosing object, or of the
      --  target of an assignment of an enclosing object). If the block is
      --  pinned, it is detached (it is then finalized and freed by its last
      --  unpin, see Process_Pin_Region) and Program_Error is raised. The
      --  explicit releases are checked before (see Expand_Optional_
      --  Assignment).

      if Checked then
         Append_To (Then_Stmts,
           Make_If_Statement (Loc,
             Condition       =>
               Make_And_Then (Loc,
                 Left_Opnd  =>
                   Make_Op_Ne (Loc,
                     Left_Opnd  =>
                       New_Occurrence_Of (RTE (RE_Pins_In_Use), Loc),
                     Right_Opnd => Make_Integer_Literal (Loc, 0)),
                 Right_Opnd =>
                   Make_Function_Call (Loc,
                     Name                   =>
                       New_Occurrence_Of (RTE (RE_Detach), Loc),
                     Parameter_Associations => New_List (
                       Make_Block_Address
                         (New_Occurrence_Of (Old_Ptr, Loc))))),
             Then_Statements => New_List (
               Make_Procedure_Call_Statement (Loc,
                 Name =>
                   New_Occurrence_Of (RTE (RE_Raise_In_Use), Loc)))));
      end if;

      if Needs_Finalization (Typ) then
         Obj_Ref :=
           Make_Explicit_Dereference (Loc,
             Prefix => New_Occurrence_Of (Old_Ptr, Loc));
         Set_Etype (Obj_Ref, Typ);

         Fin_Call := Make_Final_Call (Obj_Ref => Obj_Ref, Typ => Typ);

         if Present (Fin_Call) then
            Append_To (Then_Stmts, Fin_Call);
         end if;
      end if;

      Append_To (Then_Stmts,
        Make_Free_Statement (Loc,
          Expression => New_Occurrence_Of (Old_Ptr, Loc)));

      Append_To (Bodies,
        Make_Body (Fin_Id,
          Decls => New_List (
            Make_Object_Declaration (Loc,
              Defining_Identifier => Old_Ptr,
              Constant_Present    => True,
              Object_Definition   => New_Occurrence_Of (Ptr, Loc),
              Expression          => Comp_Ref)),
          Stmts => New_List (
            Make_Assignment_Statement (Loc,
              Name       => Comp_Ref,
              Expression => Make_Null (Loc)),
            Make_If_Statement (Loc,
              Condition       =>
                Make_Op_Ne (Loc,
                  Left_Opnd  => New_Occurrence_Of (Old_Ptr, Loc),
                  Right_Opnd => Make_Null (Loc)),
              Then_Statements => Then_Stmts))));

      --  Generate:
      --    procedure TNID (V : TNIR) is
      --    begin
      --       [Deep_]Finalize (V.all);
      --       free V;
      --    end TNID;

      --  Release of a block detached by Finalize, called by its last unpin

      if Needs_Finalization (Typ) then
         Obj_Ref :=
           Make_Explicit_Dereference (Loc,
             Prefix => Make_Identifier (Loc, Name_V));
         Set_Etype (Obj_Ref, Typ);

         Fin_Call := Make_Final_Call (Obj_Ref => Obj_Ref, Typ => Typ);

         if Present (Fin_Call) then
            Append_To (Rel_Stmts, Fin_Call);
         end if;
      end if;

      Append_To (Rel_Stmts,
        Make_Free_Statement (Loc,
          Expression => Make_Identifier (Loc, Name_V)));

      if Checked then
         Append_To (Bodies,
           Make_Body (Rel_Id,
             Decls => New_List,
             Stmts => Rel_Stmts));
      end if;

      --  Generate:
      --    function TNIE (L, R : TNI) return Boolean is
      --    begin
      --       if L._p = null or else R._p = null then
      --          return L._p = R._p;
      --       end if;
      --       return L._p.all = R._p.all;
      --    end TNIE;

      --  The designated values are compared with the equality that applies
      --  to a component of type T in the predefined equality of an enclosing
      --  type (RM 4.5.2(14/3, 24/3)): the primitive equality of a record
      --  type, which may be user-defined, and the predefined equality of an
      --  array type. For a private type, its primitive equality, which may
      --  be user-defined in its visible part (Unbounded_String): the bodies
      --  are analyzed where it may not be directly visible.

      if Is_Record_Type (Typ) or else Is_Private_Type (Typ) then
         Eq_Expr :=
           Build_Eq_Call
             (Typ, Loc,
              Make_Explicit_Dereference (Loc, Comp_Ref (Name_L)),
              Make_Explicit_Dereference (Loc, Comp_Ref (Name_R)));
      end if;

      if No (Eq_Expr) then
         Eq_Expr :=
           Make_Op_Eq (Loc,
             Left_Opnd  => Make_Explicit_Dereference (Loc, Comp_Ref (Name_L)),
             Right_Opnd =>
               Make_Explicit_Dereference (Loc, Comp_Ref (Name_R)));
      end if;

      Eq_Stmts := New_List (
        Make_Simple_Return_Statement (Loc,
          Expression => Eq_Expr));

      --  Interference check: if the equality may execute a user-defined "=",
      --  both values are pinned during the comparison (they are passed by
      --  reference). Generate:

      --       declare
      --          PL : TNIR := null;
      --          PR : TNIR := null;
      --       begin
      --          begin
      --             Pin (L._p.all'Address);
      --             PL := L._p;
      --             Pin (R._p.all'Address);
      --             PR := R._p;
      --             return L._p.all = R._p.all;
      --          at end
      --             <unpin PR>;
      --             <unpin PL>;
      --          end;
      --       end;

      --  (The pins are taken in the block whose cleanup removes them, and a
      --  slot is set after its pin, as for Adjust.)

      if Checked and then Type_May_Run_User_Code (Typ, Equality_Op) then
         declare
            PL      : constant Entity_Id := Make_Temporary (Loc, 'L');
            PR      : constant Entity_Id := Make_Temporary (Loc, 'R');
            Cleanup : constant List_Id   := New_List;

         begin
            Append_List_To (Cleanup, Make_Unpin_Statements (PR, Ptr));
            Append_List_To (Cleanup, Make_Unpin_Statements (PL, Ptr));

            Prepend_To (Eq_Stmts,
              Make_Assignment_Statement (Loc,
                Name       => New_Occurrence_Of (PR, Loc),
                Expression => Comp_Ref (Name_R)));
            Prepend_To (Eq_Stmts, Make_Pin_Call (Comp_Ref (Name_R)));
            Prepend_To (Eq_Stmts,
              Make_Assignment_Statement (Loc,
                Name       => New_Occurrence_Of (PL, Loc),
                Expression => Comp_Ref (Name_L)));
            Prepend_To (Eq_Stmts, Make_Pin_Call (Comp_Ref (Name_L)));

            Eq_Stmts := New_List (
              Make_Block_Statement (Loc,
                Declarations               => New_List (
                  Make_Object_Declaration (Loc,
                    Defining_Identifier => PL,
                    Object_Definition   => New_Occurrence_Of (Ptr, Loc),
                    Expression          => Make_Null (Loc)),
                  Make_Object_Declaration (Loc,
                    Defining_Identifier => PR,
                    Object_Definition   => New_Occurrence_Of (Ptr, Loc),
                    Expression          => Make_Null (Loc))),
                Handled_Statement_Sequence =>
                  Make_Handled_Sequence_Of_Statements (Loc,
                    Statements => New_List (
                      Make_Pinned_Block (Eq_Stmts, Cleanup)))));
         end;
      end if;

      Append_To (Bodies,
        Make_Body (Eq_Id,
          Decls => New_List,
          Stmts => New_List (
            Make_If_Statement (Loc,
              Condition       =>
                Make_Or_Else (Loc,
                  Left_Opnd  =>
                    Make_Op_Eq (Loc,
                      Left_Opnd  => Comp_Ref (Name_L),
                      Right_Opnd => Make_Null (Loc)),
                  Right_Opnd =>
                    Make_Op_Eq (Loc,
                      Left_Opnd  => Comp_Ref (Name_R),
                      Right_Opnd => Make_Null (Loc))),
              Then_Statements => New_List (
                Make_Simple_Return_Statement (Loc,
                  Expression =>
                    Make_Op_Eq (Loc,
                      Left_Opnd  => Comp_Ref (Name_L),
                      Right_Opnd => Comp_Ref (Name_R))))))));

      Append_List_To
        (Statements (Handled_Statement_Sequence (Last (Bodies))), Eq_Stmts);

      --  Generate:
      --    function TNIM (V : in out TNI; C : Boolean) return TNI is
      --    begin
      --       if C then
      --          if Pins_In_Use /= 0 and then V._p /= null then
      --             Check_Release (V._p.all'Address);
      --          end if;
      --       end if;
      --       return R : TNI do
      --          Abort_Defer;
      --          R._p := V._p;
      --          V._p := null;
      --          Abort_Undefer;
      --       end return;
      --    end TNIM;

      --  The function of attribute Move (see Expand_Move_Attribute). The
      --  return object is created (and attached for its finalization by
      --  the caller) before the pointer is moved, and nothing can raise an
      --  exception after the move: the block always has exactly one owner.
      --  Abort is deferred so that an abort never leaves it with two.

      declare
         Mov_Stmts : constant List_Id   := New_List;
         Res       : constant Entity_Id := Make_Temporary (Loc, 'R');

      begin
         Append_To (Mov_Stmts,
           Make_Assignment_Statement (Loc,
             Name       =>
               Make_Selected_Component (Loc,
                 Prefix        => New_Occurrence_Of (Res, Loc),
                 Selector_Name => New_Occurrence_Of (Comp, Loc)),
             Expression => Comp_Ref));
         Append_To (Mov_Stmts,
           Make_Assignment_Statement (Loc,
             Name       => Comp_Ref,
             Expression => Make_Null (Loc)));

         if Abort_Allowed then
            Prepend_To (Mov_Stmts, Build_Runtime_Call (Loc, RE_Abort_Defer));
            Append_To (Mov_Stmts, Build_Runtime_Call (Loc, RE_Abort_Undefer));
         end if;

         Append_To (Bodies,
           Make_Body (Optional_Wrapper_Move (W),
             Decls => New_List,
             Stmts => New_List (
               Make_If_Statement (Loc,
                 Condition       => Make_Identifier (Loc, Name_C),
                 Then_Statements => New_List (
                   Make_Release_Check (Comp_Ref))),
               Make_Extended_Return_Statement (Loc,
                 Return_Object_Declarations => New_List (
                   Make_Object_Declaration (Loc,
                     Defining_Identifier => Res,
                     Object_Definition   => New_Occurrence_Of (W, Loc))),
                 Handled_Statement_Sequence =>
                   Make_Handled_Sequence_Of_Statements (Loc,
                     Statements => Mov_Stmts)))));
      end;

      return Bodies;
   end Make_Wrapper_Bodies;

   --------------------
   -- Mixed_Operands --
   --------------------

   procedure Mixed_Operands (N : Node_Id; Opt, Val : out Node_Id) is
   begin
      --  An operand that is still overloaded is not the optional object (see
      --  Retry_Optional_Operator), whatever its current type.

      if not Is_Overloaded (Left_Opnd (N))
        and then Is_Optional_Type (Etype (Left_Opnd (N)))
      then
         Opt := Left_Opnd (N);
         Val := Right_Opnd (N);
      else
         Opt := Right_Opnd (N);
         Val := Left_Opnd (N);
      end if;
   end Mixed_Operands;

   ---------------------------
   -- Note_Copy_In_Renaming --
   ---------------------------

   procedure Note_Copy_In_Renaming (Var : Entity_Id) is
   begin
      Append_New_Elmt (Var, Copy_In_Renamings);
   end Note_Copy_In_Renaming;

   -------------------------------
   -- Needs_Optional_Conversion --
   -------------------------------

   function Needs_Optional_Conversion
     (N    : Node_Id;
      Subp : Entity_Id) return Boolean
   is
      A : Node_Id;
      F : Entity_Id;

   begin
      if not Is_Overloadable (Subp) then
         return False;
      end if;

      A := First (Parameter_Associations (N));
      F := First_Formal (Subp);
      while Present (A) loop

         --  The formal of a named association

         if Nkind (A) = N_Parameter_Association then
            F := First_Formal (Subp);
            while Present (F)
              and then Chars (F) /= Chars (Selector_Name (A))
            loop
               Next_Formal (F);
            end loop;

            exit when No (F);

            if not Has_Compatible_Type
                     (Explicit_Actual_Parameter (A), Etype (F))
              and then Optional_Conversion_OK
                         (Etype (F), Explicit_Actual_Parameter (A))
            then
               return True;
            end if;

         else
            exit when No (F);

            if not Has_Compatible_Type (A, Etype (F))
              and then Optional_Conversion_OK (Etype (F), A)
            then
               return True;
            end if;

            Next_Formal (F);
         end if;

         Next (A);
      end loop;

      return False;
   end Needs_Optional_Conversion;

   ---------------------------
   -- Needs_Variant_Recheck --
   ---------------------------

   function Needs_Variant_Recheck (Sel : Node_Id) return Boolean is
      Comp : Entity_Id;
   begin
      if Nkind (Sel) /= N_Selected_Component
        or else not Is_Entity_Name (Selector_Name (Sel))
        or else No (Entity (Selector_Name (Sel)))
        or else Ekind (Entity (Selector_Name (Sel))) /= E_Component
        or else No (Etype (Prefix (Sel)))
        or else Is_Constrained (Etype (Prefix (Sel)))
      then
         return False;
      end if;

      Comp := Original_Record_Component (Entity (Selector_Name (Sel)));
      return Present (Comp)
        and then Present (Discriminant_Checking_Func (Comp))
        and then not Is_Unchecked_Union
                       (Implementation_Base_Type (Etype (Prefix (Sel))));
   end Needs_Variant_Recheck;

   -----------------------
   -- Make_Value_Checks --
   -----------------------

   function Make_Value_Checks
     (Ref             : Node_Id;
      S               : Entity_Id;
      Check_Range     : Boolean;
      Check_Predicate : Boolean) return List_Id
   is
      Checks : constant List_Id    := New_List;
      Inline : constant Boolean    := Is_Inline_Optional (Etype (Ref));
      Loc    : constant Source_Ptr := Sloc (Ref);

      function Bound (Name : Name_Id) return Node_Id is
        (Make_Attribute_Reference (Loc,
           Prefix         => New_Occurrence_Of (S, Loc),
           Attribute_Name => Name));
      --  S'First or S'Last

      Val : Node_Id;

   begin
      --  The value is of another type: the conversion is an unchecked one, to
      --  the base type, so that nothing is assumed.

      if Check_Range and then not Range_Checks_Suppressed (S) then
         Append_To (Checks,
           Make_Raise_Constraint_Error (Loc,
             Condition =>
               Make_And_Then (Loc,
                 Left_Opnd  => Make_Inline_Has (New_Copy_Tree (Ref)),
                 Right_Opnd =>
                   Make_Not_In (Loc,
                     Left_Opnd  =>
                       Unchecked_Convert_To (Base_Type (S),
                         Make_Inline_Value
                           (New_Copy_Tree (Ref), Checked => False)),
                     Right_Opnd =>
                       Make_Range (Loc,
                         Low_Bound  => Bound (Name_First),
                         High_Bound => Bound (Name_Last)))),
             Reason    => CE_Range_Check_Failed));
      end if;

      if Check_Predicate then
         if Inline then
            Val :=
              Unchecked_Convert_To (S,
                Make_Inline_Value (New_Copy_Tree (Ref), Checked => False));
         else
            Val := Make_Designated_Ref (New_Copy_Tree (Ref));
         end if;

         Set_Comes_From_Source (Val, True);
         Append_To (Checks,
           Make_If_Statement (Loc,
             Condition       =>
               (if Inline then Make_Inline_Has (New_Copy_Tree (Ref))
                else Make_Op_Ne (Loc,
                       Left_Opnd  => Make_Component_Ref (New_Copy_Tree (Ref)),
                       Right_Opnd => Make_Null (Loc))),
             Then_Statements => New_List (Make_Predicate_Check (S, Val))));
      end if;

      return Checks;
   end Make_Value_Checks;

   -------------------------------
   -- Operand_Type_Without_Null --
   -------------------------------

   function Operand_Type_Without_Null (T : Entity_Id) return Entity_Id is
     (if Optional_Objects_Used and then Is_Inline_Optional (T)
      then Optional_Value_Type (T)
      else T);

   --------------------------
   -- Optional_Access_Type --
   --------------------------

   function Optional_Access_Type (W : Entity_Id) return Entity_Id is
   begin
      return Etype (First_Component (Base_Type (W)));
   end Optional_Access_Type;

   -------------------------------
   -- Optional_Conditional_Type --
   -------------------------------

   function Optional_Conditional_Type (T1, T2 : Entity_Id) return Entity_Id
   is
      function With_Null (T : Entity_Id) return Entity_Id;
      --  The type of a conditional expression with a dependent expression of
      --  type T and another one that is null, or Empty

      function Wrapper_Of (T : Entity_Id) return Entity_Id;
      --  The optional wrapper of record, array or scalar type T, if there is
      --  one that can be used here, otherwise Empty

      ----------------
      -- Wrapper_Of --
      ----------------

      function Wrapper_Of (T : Entity_Id) return Entity_Id is
      begin
         if (Is_Record_Type (T)
              or else Is_Array_Type (T)
              or else Is_Private_Type (T))
           and then not Is_Optional_Wrapper (T)
         then
            return Existing_Wrapper (First_Subtype (T));

         elsif Is_Scalar_Type (T) then
            return Existing_Wrapper (First_Subtype (T));
         end if;

         return Empty;
      end Wrapper_Of;

      ---------------
      -- With_Null --
      ---------------

      function With_Null (T : Entity_Id) return Entity_Id is
      begin
         --  The type of a literal is known only from the context, which the
         --  dependent expressions are then resolved with (as for aggregates)

         if T = Any_Composite
           or else T in Universal_Integer | Universal_Real | Any_Character
         then
            return Any_Composite;
         else
            return Wrapper_Of (T);
         end if;
      end With_Null;

   --  Start of processing for Optional_Conditional_Type

   begin
      if not Null_Inclusions_Used
        or else No (T1)
        or else No (T2)
      then
         return Empty;

      elsif Optional_Types_Compatible (T1, T2)
        or else Optional_Types_Compatible (T2, T1)
      then
         return T1;

      elsif T1 = Universal_Access then
         return With_Null (T2);

      elsif T2 = Universal_Access then
         return With_Null (T1);
      end if;

      return Empty;
   end Optional_Conditional_Type;

   ----------------------------
   -- Optional_Conversion_OK --
   ----------------------------

   function Optional_Conversion_OK
     (Typ            : Entity_Id;
      N              : Node_Id;
      Overloaded_Val : Boolean := False) return Boolean
   is
      I  : Interp_Index;
      It : Interp;

   begin
      --  The implicit allocation of a copy is not a variable, it cannot be
      --  the actual of an out or in out parameter.

      if Present (Typ)
        and then Is_Optional_Type (Typ)
        and then Is_Actual_Out_Or_In_Out_Parameter (N)
      then
         return False;

      --  An aggregate whose expected type is not a wrapper type is never
      --  converted: it is an aggregate of that type (an aggregate expected
      --  as a wrapper is handled by Resolve_Optional_Conversion).

      elsif Nkind (N) in N_Aggregate
                       | N_Delta_Aggregate
                       | N_Extension_Aggregate
        and then not Is_Optional_Type (Typ)
      then
         return False;

      elsif not Is_Overloaded (N) then
         return Optional_Types_Compatible (Typ, Etype (N));

      --  If N is overloaded and a wrapper is expected, the interpretation
      --  is chosen when the qualified expression T'(N) is resolved (see
      --  Resolve_Optional_Conversion).

      elsif Present (Typ) and then Is_Optional_Type (Typ) then
         Get_First_Interp (N, I, It);
         while Present (It.Typ) loop
            if Optional_Types_Compatible (Typ, It.Typ) then
               return True;
            end if;

            Get_Next_Interp (I, It);
         end loop;

      elsif Overloaded_Val then
         return Present (Optional_Interp (Typ, N));
      end if;

      return False;
   end Optional_Conversion_OK;

   --------------------------
   -- Optional_Copy_Needed --
   --------------------------

   function Optional_Copy_Needed
     (Actual : Node_Id;
      Formal : Entity_Id) return Boolean
   is
      A : Node_Id   := Actual;
      T : Entity_Id := Etype (Formal);

   begin
      if not Is_Type (T) or else not Is_Optional_Type (T) then
         return False;

      --  A boxed optional is not copied into the parameter block of an entry,
      --  see Check_Boxed_Actual_Subtype. For mode in, the value has been
      --  checked, and is passed by reference. The subprograms of the wrapper
      --  need the object itself, whatever its subtype.

      elsif Is_Optional_Wrapper (T)
        and then (Ekind (Formal) = E_In_Parameter
                   or else Is_Entry (Scope (Formal))
                   or else (Is_Subprogram (Scope (Formal))
                             and then Is_Init_Proc (Scope (Formal)))
                   or else Scope (Formal) in Optional_Wrapper_Adjust (T)
                                           | Optional_Wrapper_Finalize (T)
                                           | Optional_Wrapper_Move (T))
      then
         return False;

      elsif Ekind (Formal) = E_In_Parameter then
         return not Known_In_Optional_Subtype (A, T);
      end if;

      --  The actual is a name, possibly a view conversion, whose subtype is
      --  then also taken by the value, in both directions for mode in out

      loop
         if (Ekind (Formal) = E_In_Out_Parameter
              and then not Optional_Subtype_Within (Etype (A), T))
           or else not Optional_Subtype_Within (T, Etype (A))
         then
            return True;
         end if;

         exit when Nkind (A) /= N_Type_Conversion;

         T := Etype (A);
         A := Expression (A);

         --  A view conversion that changes the representation of the value

         if Is_Scalar_Optional_Conversion (T, Etype (A)) then
            return True;
         end if;
      end loop;

      --  The value of a formal of mode out passed on for mode in out

      return Ekind (Formal) = E_In_Out_Parameter
        and then not Known_In_Optional_Subtype (A, Etype (Formal));
   end Optional_Copy_Needed;

   --------------------------
   -- Optional_Deref_Owner --
   --------------------------

   function Optional_Deref_Owner (D : Node_Id) return Node_Id is
      P : Node_Id;

   begin
      if Nkind (D) /= N_Explicit_Dereference then
         return Empty;

      elsif Is_Optional_Dereference (D) then
         return Prefix (Prefix (D));
      end if;

      --  The side effects of P._p may have been removed by the check of the
      --  dereference, leaving Rnn.all

      P := Prefix (D);

      if Is_Rewrite_Substitution (P) then
         P := Original_Node (P);

         if Nkind (P) = N_Selected_Component
           and then Chars (Selector_Name (P)) = Wrapper_Component_Name
           and then Present (Etype (Prefix (P)))
           and then Is_Optional_Wrapper (Etype (Prefix (P)))
         then
            return Prefix (P);
         end if;
      end if;

      return Empty;
   end Optional_Deref_Owner;

   ------------------------------
   -- Optional_Designated_Type --
   ------------------------------

   function Optional_Designated_Type (W : Entity_Id) return Entity_Id is
   begin
      return Designated_Type (Optional_Access_Type (W));
   end Optional_Designated_Type;

   ----------------------------
   -- Optional_Initial_Value --
   ----------------------------

   function Optional_Initial_Value
     (Actual : Node_Id;
      Formal : Entity_Id) return Node_Id
   is
      A : Node_Id := Actual;

   begin
      if Ekind (Formal) = E_Out_Parameter
        and then Is_Inline_Optional (Etype (Formal))
      then
         while Nkind (A) = N_Type_Conversion loop
            A := Expression (A);
         end loop;
      end if;

      return A;
   end Optional_Initial_Value;

   ---------------------------
   -- Optional_Objects_Used --
   ---------------------------

   function Optional_Objects_Used return Boolean is
   begin
      return Null_Inclusions_Used;
   end Optional_Objects_Used;

   ---------------------
   -- Optional_Interp --
   ---------------------

   function Optional_Interp (Typ : Entity_Id; N : Node_Id) return Entity_Id
   is
      I      : Interp_Index;
      It     : Interp;
      Result : Entity_Id := Empty;

   begin
      if No (Typ) or else Is_Optional_Type (Typ) then
         return Empty;
      end if;

      Get_First_Interp (N, I, It);
      while Present (It.Typ) loop
         if Is_Optional_Type (Base_Type (It.Typ))
           and then Optional_Types_Compatible (Typ, It.Typ)
         then
            if No (Result) then
               Result := Base_Type (It.Typ);
            elsif Result /= Base_Type (It.Typ) then
               return Empty;
            end if;
         end if;

         Get_Next_Interp (I, It);
      end loop;

      return Result;
   end Optional_Interp;

   --------------------------------
   -- Optional_Rewritten_Operand --
   --------------------------------

   function Optional_Rewritten_Operand (N : Node_Id) return Node_Id is
      function Source_Operand (E : Node_Id) return Node_Id is
        (if Nkind (E) = N_Qualified_Expression
           and then not Comes_From_Source (E)
           and then Original_Node (E) = E
         then Expression (E)
         else E);
      --  Skip the qualification of an overloaded operand by its optional type
      --  (see Resolve_Optional_Conversion).

      Alloc : Node_Id;

   begin
      if not Null_Inclusions_Used or else No (N) then
         return Empty;

      --  E._p.all

      elsif Is_Optional_Dereference (N) then
         return Source_Operand (Prefix (Prefix (N)));

      --  T'(E), an operand of an operator (see Retry_Optional_Operator)

      elsif Nkind (N) = N_Qualified_Expression
        and then not Comes_From_Source (N)
        and then Original_Node (N) /= N
        and then (Is_Optional_Dereference (Expression (N))
                   or else (Present (Etype (Expression (N)))
                             and then Is_Optional_Wrapper
                                        (Etype (Expression (N)))))
      then
         return Expression (N);

      --  (_p => new T'(E))

      --  E._v

      elsif Is_Inline_Value (N) then
         return Source_Operand (Prefix (N));

      --  (_h => True, _v => T'(E))

      elsif Is_Optional_Aggregate (N)
        and then List_Length (Component_Associations (N)) = 2
      then
         Alloc := Expression (Next (First (Component_Associations (N))));

         --  T'(E) is folded if E is static (an enumeration literal keeps its
         --  entity only in the original node)

         if Present (Alloc)
           and then Nkind (Original_Node (Alloc)) = N_Qualified_Expression
         then
            return Expression (Original_Node (Alloc));
         end if;

      elsif Is_Optional_Aggregate (N) then
         Alloc := Expression (First (Component_Associations (N)));

         if Nkind (Alloc) = N_Allocator
           and then Nkind (Expression (Alloc)) = N_Qualified_Expression
         then
            Alloc := Expression (Expression (Alloc));

            --  S (T'(E))

            if Nkind (Alloc) = N_Type_Conversion
              and then not Comes_From_Source (Alloc)
              and then Nkind (Expression (Alloc)) = N_Qualified_Expression
            then
               Alloc := Expression (Expression (Alloc));
            end if;

            return Alloc;
         end if;
      end if;

      return Empty;
   end Optional_Rewritten_Operand;

   -----------------------------
   -- Optional_Subtype_Within --
   -----------------------------

   function Optional_Subtype_Within (Sub1, Sub2 : Entity_Id) return Boolean is
   begin
      return No (Optional_Scalar_Subtype (Sub2))
        or else Optional_Scalar_Subtype (Sub1) = Optional_Scalar_Subtype (Sub2)
        or else (Is_Optional_Type (Sub1)
                  and then Subtypes_Statically_Compatible (Sub1, Sub2));
   end Optional_Subtype_Within;

   -------------------------------
   -- Optional_Types_Compatible --
   -------------------------------

   function Optional_Types_Compatible
     (Typ    : Entity_Id;
      Actual : Entity_Id) return Boolean
   is
   begin
      if No (Typ)
        or else No (Actual)
        or else Typ = Any_Type
        or else Actual = Any_Type
      then
         return False;

      elsif Is_Optional_Type (Typ) then
         return not Is_Optional_Type (Actual)
           and then Covers (Optional_Value_Type (Typ), Actual);

      elsif Is_Optional_Type (Actual) then
         return Covers (Typ, Optional_Value_Type (Actual));

      else
         return False;
      end if;
   end Optional_Types_Compatible;

   ----------------------------
   -- Optional_Value_Subtype --
   ----------------------------

   function Optional_Value_Subtype (W : Entity_Id) return Entity_Id is
   begin
      if Present (Optional_Scalar_Subtype (W)) then
         return Optional_Scalar_Subtype (W);
      else
         return Optional_Value_Type (W);
      end if;
   end Optional_Value_Subtype;

   -------------------------
   -- Optional_Value_Type --
   -------------------------

   function Optional_Value_Type (W : Entity_Id) return Entity_Id is
   begin
      if Is_Inline_Optional (W) then
         return Etype (Next_Component (First_Component (Base_Type (W))));
      else
         return Optional_Designated_Type (W);
      end if;
   end Optional_Value_Type;

   ---------------------------
   -- Order_Aggregate_Moves --
   ---------------------------

   procedure Order_Aggregate_Moves (N : Node_Id) is
      function Has_Move (E : Node_Id) return Boolean;
      --  True if component expression E is a call to the Move function of
      --  an optional wrapper (see Expand_Move_Attribute), or a subaggregate
      --  with such a component, through qualified expressions

      --------------
      -- Has_Move --
      --------------

      function Has_Move (E : Node_Id) return Boolean is
         X     : Node_Id := E;
         Assoc : Node_Id;
         Elmt  : Node_Id;
         Subp  : Entity_Id;
         Typ   : Entity_Id;

      begin
         while Nkind (X) = N_Qualified_Expression loop
            X := Expression (X);
         end loop;

         case Nkind (X) is
            when N_Function_Call =>
               if Is_Entity_Name (Name (X))
                 and then Present (Entity (Name (X)))
                 and then Ekind (Entity (Name (X))) = E_Function
               then
                  Subp := Entity (Name (X));
                  Typ  := Base_Type (Etype (Subp));

                  return Is_Optional_Wrapper (Typ)
                    and then Subp = Optional_Wrapper_Move (Typ);
               end if;

            when N_Aggregate =>
               Elmt := First (Expressions (X));
               while Present (Elmt) loop
                  if Has_Move (Elmt) then
                     return True;
                  end if;

                  Next (Elmt);
               end loop;

               Assoc := First (Component_Associations (X));
               while Present (Assoc) loop
                  if Nkind (Assoc) = N_Component_Association
                    and then not Box_Present (Assoc)
                    and then Has_Move (Expression (Assoc))
                  then
                     return True;
                  end if;

                  Next (Assoc);
               end loop;

            when others =>
               null;
         end case;

         return False;
      end Has_Move;

      --  Local variables

      Assoc : Node_Id;
      Moves : List_Id;
      Nxt   : Node_Id;

   --  Start of processing for Order_Aggregate_Moves

   begin
      if not Is_Record_Type (Etype (N))
        or else Present (Expressions (N))
        or else No (Component_Associations (N))
      then
         return;
      end if;

      Moves := New_List;
      Assoc := First (Component_Associations (N));
      while Present (Assoc) loop
         Nxt := Next (Assoc);

         if Nkind (Assoc) = N_Component_Association
           and then not Box_Present (Assoc)
           and then Has_Move (Expression (Assoc))
         then
            Remove (Assoc);
            Append (Assoc, Moves);
         end if;

         Assoc := Nxt;
      end loop;

      Append_List (Moves, Component_Associations (N));
   end Order_Aggregate_Moves;

   ----------------------------
   -- Order_Optional_Actuals --
   ----------------------------

   procedure Order_Optional_Actuals
     (N       : Node_Id;
      Subp    : Entity_Id;
      Risky   : out Boolean;
      Hoisted : out Boolean)
   is
      A : Node_Id;
      F : Entity_Id;

      function Actual_For (F : Entity_Id) return Boolean;
      --  True if A is the actual for formal F (as in Resolve_Actuals)

      ----------------
      -- Actual_For --
      ----------------

      function Actual_For (F : Entity_Id) return Boolean is
      begin
         return Present (A)
           and then (Nkind (Parent (A)) /= N_Parameter_Association
                      or else Chars (Selector_Name (Parent (A))) = Chars (F));
      end Actual_For;

   --  Start of processing for Order_Optional_Actuals

   begin
      Risky   := False;
      Hoisted := False;

      if not Expander_Active or else not Null_Inclusions_Used then
         return;
      end if;

      --  Look for an actual that is a name evaluated before the call and
      --  that goes through the dereference of an optional object. The
      --  default expression of a formal without actual is inserted later
      --  as its actual.

      A := First_Actual (N);
      F := First_Formal (Subp);
      while Present (F) loop
         if Actual_For (F) then
            if Is_Risky_Actual (A, F) then
               Risky := True;
            end if;

            Next_Actual (A);

         elsif Present (Default_Value (F))
           and then Is_Risky_Actual (Default_Value (F), F)
         then
            Risky := True;
         end if;

         Next_Formal (F);
      end loop;

      if not Risky then
         return;
      end if;

      --  Evaluate first the actuals of mode in that may have side effects

      A := First_Actual (N);
      F := First_Formal (Subp);
      while Present (F) loop
         if Actual_For (F) then
            if Ekind (F) = E_In_Parameter
              and then not Has_No_Side_Effects (A)
              and then not Is_Risky_Actual (A, F)
              and then Etype (F) /= Any_Type
              and then not Is_Access_Type (Etype (F))
              and then not Is_Tagged_Type (Etype (F))
            then
               Resolve (A, Etype (F));

               if Nkind (A) in N_Subexpr
                 and then Etype (A) /= Any_Type
                 and then not Side_Effect_Free (A)
               then
                  Remove_Side_Effects (A);
                  Hoisted := True;
               end if;
            end if;

            Next_Actual (A);
         end if;

         Next_Formal (F);
      end loop;
   end Order_Optional_Actuals;

   ----------------------------
   -- Order_Optional_Default --
   ----------------------------

   procedure Order_Optional_Default
     (F       : Entity_Id;
      Actual  : Node_Id;
      Hoisted : in out Boolean)
   is
   begin
      --  As for the explicit actuals in Order_Optional_Actuals (a default
      --  actual is of mode in).

      if not Has_No_Side_Effects (Actual)
        and then not Is_Risky_Actual (Actual, F)
        and then Etype (F) /= Any_Type
        and then not Is_Access_Type (Etype (F))
        and then not Is_Tagged_Type (Etype (F))
        and then Nkind (Actual) in N_Subexpr
        and then Etype (Actual) /= Any_Type
        and then not Side_Effect_Free (Actual)
      then
         Remove_Side_Effects (Actual);
         Hoisted := True;
      end if;
   end Order_Optional_Default;

   ---------------------------------
   -- Prepare_Optional_Derivation --
   ---------------------------------

   procedure Prepare_Optional_Derivation (N : Node_Id) is
      Def   : constant Node_Id := Type_Definition (N);
      Indic : constant Node_Id := Subtype_Indication (Def);
      Mark  : constant Node_Id :=
        (if Nkind (Indic) = N_Subtype_Indication
         then Subtype_Mark (Indic)
         else Indic);

      function Declare_Predicate_Subtype (S : Entity_Id) return Entity_Id;
      --  S has a predicate of its own, for optional objects. Null satisfies
      --  it and is not checked (RM 3.2.4(29.2)), so that it can be given to
      --  the values. Declare before N, and return

      --    subtype DNS is V [constraint]
      --      with Dynamic_Predicate => VB (DNS) in S;

      --  where V is the subtype of the values of S, and VB its base type.

      -------------------------------
      -- Declare_Predicate_Subtype --
      -------------------------------

      function Declare_Predicate_Subtype (S : Entity_Id) return Entity_Id is
         Loc  : constant Source_Ptr := Sloc (Mark);
         V    : constant Entity_Id  := Optional_Value_Subtype (S);
         Sub  : constant Entity_Id  :=
           Make_Defining_Identifier (Loc,
             New_External_Name (Chars (Defining_Identifier (N)), "NS"));
         Decl : Node_Id;
         Ind  : Node_Id := New_Occurrence_Of (V, Loc);

      begin
         if Mark /= Indic then
            Ind :=
              Make_Subtype_Indication (Loc,
                Subtype_Mark => Ind,
                Constraint   => Relocate_Node (Constraint (Indic)));
         end if;

         Decl :=
           Make_Subtype_Declaration (Loc,
             Defining_Identifier => Sub,
             Subtype_Indication  => Ind);
         Set_Aspect_Specifications (Decl, New_List (
           Make_Aspect_Specification (Loc,
             Identifier => Make_Identifier (Loc, Name_Dynamic_Predicate),
             Expression =>
               Make_In (Loc,
                 Left_Opnd  =>
                   Make_Type_Conversion (Loc,
                     Subtype_Mark => New_Occurrence_Of (Base_Type (V), Loc),
                     Expression   => Make_Identifier (Loc, Chars (Sub))),
                 Right_Opnd => New_Occurrence_Of (S, Loc)))));

         --  Its predicate check must be that of a subtype declared in the
         --  source, see Declare_Internal_Subtype.

         Set_Comes_From_Source (Decl);
         Insert_Before (N, Decl);
         Analyze (Decl);

         --  Sub is not marked as internal: the predicate names it, and may be
         --  analyzed when the declarations of a package are installed again
         --  for its body.

         return Sub;
      end Declare_Predicate_Subtype;

      --  Local variables

      New_Mark : Node_Id;
      S        : Entity_Id;

   --  Start of processing for Prepare_Optional_Derivation

   begin
      if not Null_Inclusions_Used
        or else Null_Exclusion_Present (Def)
        or else Present (Record_Extension_Part (Def))
        or else Is_Generic_Type (Defining_Identifier (N))
      then
         return;
      end if;

      Find_Type (Mark);

      if not Is_Entity_Name (Mark)
        or else No (Entity (Mark))
        or else not Is_Type (Entity (Mark))
        or else not Is_Inline_Optional (Entity (Mark))
      then
         return;
      end if;

      S := Entity (Mark);

      if Has_Predicates (S) then
         Set_Subtype_Indication (Def,
           New_Occurrence_Of (Declare_Predicate_Subtype (S), Sloc (Mark)));
         Set_Null_Inclusion_Present (N);
         return;
      end if;

      New_Mark := New_Occurrence_Of (S, Sloc (Mark));
      Set_Null_Exclusion_Present (Def);
      Set_Null_Inclusion_Present (N);

      --  The subtype mark is not changed, but replaced: in a template, S is
      --  the entity that must be saved for the instances, whereas the null
      --  exclusion replaces it by a subtype that excludes null.

      if Mark = Indic then
         Set_Subtype_Indication (Def, New_Mark);
      else
         Set_Subtype_Mark (Indic, New_Mark);
      end if;
   end Prepare_Optional_Derivation;

   -----------------------------------
   -- Propagate_Optional_Invariants --
   -----------------------------------

   function Propagate_Optional_Invariants (Typ : Entity_Id) return Boolean is
      Visited : Elist_Id := No_Elist;
      --  The types whose components have been examined

      function Checked_Type (Comp_Typ : Entity_Id) return Entity_Id is
        (if Is_Optional_Type (Comp_Typ) then Invariant_Value_Type (Comp_Typ)
         else Base_Type (Comp_Typ));
      --  The base type whose invariants are checked for a component of type
      --  Comp_Typ.

      function Freezing_Done (T : Entity_Id) return Boolean;
      --  True if the freeze node of T has been expanded, or if T is frozen and
      --  has none: the body of an invariant procedure would not be built any
      --  more, so that the invariant flag of T is final. This is not the case
      --  yet for a type that is frozen after its components, which may well be
      --  those that are being frozen now, although Is_Frozen is already set.

      function Reaches (T : Entity_Id) return Boolean;
      --  True if base type T has invariants, or if its freezing is not done
      --  yet and it will have some because of its components.

      -------------------
      -- Freezing_Done --
      -------------------

      function Freezing_Done (T : Entity_Id) return Boolean is
        (Is_Frozen (T)
          and then (not Has_Delayed_Freeze (T)
                     or else (Present (Freeze_Node (T))
                               and then Analyzed (Freeze_Node (T)))));

      -------------
      -- Reaches --
      -------------

      function Reaches (T : Entity_Id) return Boolean is
         Comp : Entity_Id;
         U    : constant Entity_Id := Underlying_Type (T);

      begin
         if Has_Invariants (T) then
            return True;

         elsif No (U) then
            return False;

         elsif Has_Invariants (U) then
            return True;

         elsif Freezing_Done (U)
           or else (Present (Visited) and then Contains (Visited, U))
         then
            return False;
         end if;

         Append_New_Elmt (U, To => Visited);

         if Is_Array_Type (U) then
            return Reaches (Checked_Type (Component_Type (U)));

         elsif Is_Record_Type (U) then

            --  The same components as in Freeze.Freeze_Record_Type

            Comp := First_Component (U);
            while Present (Comp) loop
               if Comes_From_Source (Comp)
                 and then Reaches (Checked_Type (Etype (Comp)))
               then
                  return True;
               end if;

               Next_Component (Comp);
            end loop;
         end if;

         return False;
      end Reaches;

      --  Local variables

      T : Entity_Id;

   --  Start of processing for Propagate_Optional_Invariants

   begin
      if not Null_Inclusions_Used
        or else GNATprove_Mode
        or else not Is_Optional_Type (Typ)
      then
         return False;
      end if;

      T := Invariant_Value_Type (Typ);

      if Has_Invariants (T) then
         return True;

      elsif not Expander_Active
        or else Inside_A_Generic
        or else not Reaches (T)
      then
         return False;
      end if;

      --  T may be private. Its invariant procedure is called by that of the
      --  enclosing type, whose body may be built before T is frozen.

      T := Base_Type (Underlying_Type (T));

      if not Has_Invariants (T) then
         Set_Has_Own_Invariants (T);
      end if;

      Declare_Invariant_Procedure (T);

      return True;
   end Propagate_Optional_Invariants;

   ---------------------
   -- Pin_Dereference --
   ---------------------

   procedure Pin_Dereference
     (D      : Node_Id;
      Slot   : Entity_Id;
      Repin  : Boolean;
      Shared : Boolean := False)
   is
      P   : constant Node_Id    := Prefix (D);
      Loc : constant Source_Ptr := Sloc (D);
      Ptr : constant Entity_Id  := Base_Type (Etype (P));
      Tmp : constant Entity_Id  := Make_Temporary (Loc, 'P');
      Pin      : List_Id;
      Rechecks : List_Id;

   begin
      --  Generate:
      --    (do
      --        Tmp : constant TNIR := P;
      --        [constraint_error when Tmp = null "access check failed"]
      --        if Tmp /= Slot then
      --           <unpin Slot>;
      --           Pin (Tmp.all'Address);
      --           Slot := Tmp;
      --        end if;
      --     in Tmp)

      --  The previous pin of the slot is removed when the dereference is
      --  evaluated again for another block (in a loop of the region).
      --  Otherwise the dereference is evaluated at most once and the slot
      --  is null at this point. Generate:
      --    (do
      --        Tmp : constant TNIR := P;
      --        [constraint_error when Tmp = null "access check failed"]
      --        Pin (Tmp.all'Address);
      --        Slot := Tmp;
      --     in Tmp)

      Pin := New_List (
        Make_Procedure_Call_Statement (Loc,
          Name                   => New_Occurrence_Of (RTE (RE_Pin), Loc),
          Parameter_Associations => New_List (
            Make_Block_Address (New_Occurrence_Of (Tmp, Loc)))),
        Make_Assignment_Statement (Loc,
          Name       => New_Occurrence_Of (Slot, Loc),
          Expression => New_Occurrence_Of (Tmp, Loc)));

      --  Generate, for a shared slot:
      --    if Tmp /= Slot then
      --       if Slot /= null then
      --          Raise_In_Use;
      --       end if;
      --       Pin (Tmp.all'Address);
      --       Slot := Tmp;
      --    end if;

      if Shared then
         Prepend_To (Pin,
           Make_If_Statement (Loc,
             Condition       =>
               Make_Op_Ne (Loc,
                 Left_Opnd  => New_Occurrence_Of (Slot, Loc),
                 Right_Opnd => Make_Null (Loc)),
             Then_Statements => New_List (
               Make_Procedure_Call_Statement (Loc,
                 Name =>
                   New_Occurrence_Of (RTE (RE_Raise_In_Use), Loc)))));
         Pin := New_List (
           Make_If_Statement (Loc,
             Condition       =>
               Make_Op_Ne (Loc,
                 Left_Opnd  => New_Occurrence_Of (Tmp, Loc),
                 Right_Opnd => New_Occurrence_Of (Slot, Loc)),
             Then_Statements => Pin));

      elsif Repin then
         Prepend_List_To (Pin, Make_Unpin_Statements (Slot, Ptr));
         Pin := New_List (
           Make_If_Statement (Loc,
             Condition       =>
               Make_Op_Ne (Loc,
                 Left_Opnd  => New_Occurrence_Of (Tmp, Loc),
                 Right_Opnd => New_Occurrence_Of (Slot, Loc)),
             Then_Statements => Pin));
      end if;

      --  The access check of the dereference is made again here, whatever
      --  the slot holds: the check made before (in the actions of the
      --  region) may have been followed by a call that released the value,
      --  and a shared or loop slot may be null too (if the first dereference
      --  of the name was not evaluated, or after an unpin), in which case
      --  Tmp = Slot must not skip the check. It is made even if access
      --  checks are suppressed at this point: the expander suppresses all
      --  the checks (other than this one) in the code it makes for some
      --  constructs (the component assignments of an aggregate, for
      --  example), whose checks were made before, possibly before a call
      --  that releases the value (the verifier relies on this check).

      Prepend_To (Pin,
        Make_Raise_Constraint_Error (Loc,
          Condition =>
            Make_Op_Eq (Loc,
              Left_Opnd  => New_Occurrence_Of (Tmp, Loc),
              Right_Opnd => Make_Null (Loc)),
          Reason    => CE_Access_Check_Failed));

      --  The discriminant checks of the components of the name of the
      --  pointer that depend on a discriminant that may change are made
      --  again too, for the same reason: a call that comes between the
      --  checks made in the actions of the region and the pin could have
      --  changed the discriminant, and the pointer would be read in the
      --  storage of another variant (RM 3.7.2(4)). The verifier relies on
      --  these checks as well.

      Rechecks := Make_Variant_Rechecks (P);

      Prepend_To (Pin,
        Make_Object_Declaration (Loc,
          Defining_Identifier => Tmp,
          Constant_Present    => True,
          Object_Definition   => New_Occurrence_Of (Ptr, Loc),
          Expression          => Relocate_Node (P)));

      if Present (Rechecks) then
         Prepend_List_To (Pin, Rechecks);
      end if;

      Rewrite (P,
        Make_Expression_With_Actions (Loc,
          Actions    => Pin,
          Expression => New_Occurrence_Of (Tmp, Loc)));

      Analyze_And_Resolve (P, Ptr, Suppress => All_Checks);
      Set_Deref_State (D, Pinned, Slot);
   end Pin_Dereference;

   ------------------------
   -- Pin_Adjusted_Parts --
   ------------------------

   function Pin_Adjusted_Parts
     (Typ   : Entity_Id;
      Stmts : List_Id) return List_Id
   is
      Loc  : constant Source_Ptr := Sloc (Typ);
      U    : constant Entity_Id  := Underlying_Type (Typ);
      Mark : Entity_Id;
      Pins : List_Id;

   begin
      if No (U)
        or else Is_Optional_Wrapper (Base_Type (U))
        or else not Has_Optional_Component (Base_Type (U))
        or else not Type_May_Run_User_Code (U, Copy_Op)
        or else not RTE_Available (RE_Pin_Group)
      then
         return Stmts;
      end if;

      Pins := Make_Group_Pins (U, Make_Identifier (Loc, Name_V), Loc);

      if Is_Empty_List (Pins) then
         return Stmts;
      end if;

      --  Generate:
      --    declare
      --       Mark : constant Natural := Group_Mark;
      --    begin
      --       begin
      --          <pin the blocks owned directly by V>
      --          <Stmts>
      --       at end
      --          Unpin_Group (Mark);
      --       end;
      --    end;

      Mark := Make_Temporary (Loc, 'M');
      Append_List_To (Pins, Stmts);

      declare
         Inner : constant Node_Id :=
           Make_Block_Statement (Loc,
             Declarations               => New_List,
             Handled_Statement_Sequence =>
               Make_Handled_Sequence_Of_Statements (Loc,
                 Statements => Pins));
      begin
         Set_Cleanup_Actions (Inner, New_List (
           Make_Procedure_Call_Statement (Loc,
             Name                   =>
               New_Occurrence_Of (RTE (RE_Unpin_Group), Loc),
             Parameter_Associations => New_List (
               New_Occurrence_Of (Mark, Loc)))));

         return New_List (
           Make_Block_Statement (Loc,
             Declarations               => New_List (
               Make_Object_Declaration (Loc,
                 Defining_Identifier => Mark,
                 Constant_Present    => True,
                 Object_Definition   =>
                   New_Occurrence_Of (Standard_Natural, Loc),
                 Expression          =>
                   Make_Function_Call (Loc,
                     Name =>
                       New_Occurrence_Of (RTE (RE_Group_Mark), Loc)))),
             Handled_Statement_Sequence =>
               Make_Handled_Sequence_Of_Statements (Loc,
                 Statements => New_List (Inner))));
      end;
   end Pin_Adjusted_Parts;

   -----------------------
   -- Pin_Iterator_Name --
   -----------------------

   procedure Pin_Iterator_Name (Decl : Node_Id) is
      Loc : constant Source_Ptr := Sloc (Decl);

      Derefs : Elist_Id := No_Elist;

      function Visit (Nod : Node_Id) return Traverse_Result;
      --  Collect the dereferences to pin

      -----------
      -- Visit --
      -----------

      function Visit (Nod : Node_Id) return Traverse_Result is
      begin
         if Is_Pinnable_Dereference (Nod) and then not Is_Fresh_Root (Nod)
         then
            Append_New_Elmt (Nod, Derefs);
         end if;

         return OK;
      end Visit;

      procedure Collect is new Traverse_Proc (Visit);

      --  Local variables

      Elmt     : Elmt_Id;
      First_D  : Node_Id := Empty;
      Slot     : Entity_Id;
      Slot_Dcl : Node_Id;
      Unpins   : constant List_Id := New_List;

   --  Start of processing for Pin_Iterator_Name

   begin
      if not Pins_Enabled
        or else Nkind (Decl) /= N_Object_Renaming_Declaration
        or else not Is_List_Member (Decl)
      then
         return;
      end if;

      --  All the dereferences of the name are pinned, also those in the
      --  actuals of a call (an iterator object returned by a function such
      --  as Iterate refers to its container).

      Collect (Name (Decl));

      if No (Derefs) then
         return;
      end if;

      Elmt := First_Elmt (Derefs);
      while Present (Elmt) loop
         Slot := Make_Temporary (Loc, 'G');
         Set_Address_Taken (Slot);

         Slot_Dcl :=
           Make_Object_Declaration (Loc,
             Defining_Identifier => Slot,
             Object_Definition   =>
               New_Occurrence_Of
                 (Base_Type (Etype (Prefix (Node (Elmt)))), Loc),
             Expression          => Make_Null (Loc));

         Insert_Before (Decl, Slot_Dcl);
         Analyze (Slot_Dcl, Suppress => All_Checks);
         Set_Is_Known_Null (Slot, False);
         Set_Current_Value (Slot, Empty);

         if No (First_D) then
            First_D := Slot_Dcl;
         end if;

         Pin_Dereference (Node (Elmt), Slot, Repin => False);
         Append_List_To (Unpins,
           Make_Unpin_Statements (Slot, Base_Type (Etype (Slot))));

         Next_Elmt (Elmt);
      end loop;

      Append_New_Elmt (Defining_Entity (Decl), Loop_Renamings);
      Append_New_Elmt
        (Make_Block_Statement (Loc,
           Declarations               => No_List,
           Handled_Statement_Sequence =>
             Make_Handled_Sequence_Of_Statements (Loc,
               Statements => Unpins)),
         Loop_Unpins);
      Append_New_Elmt (First_D, Loop_Firsts);
   end Pin_Iterator_Name;

   ------------------
   -- Pins_Enabled --
   ------------------

   function Pins_Enabled return Boolean is
      Subp : Entity_Id;
      Typ  : Entity_Id;

   begin
      if not Null_Inclusions_Used
        or else not Expander_Active
        or else Interference_Checks_Suppressed (Empty)
      then
         return False;
      end if;

      --  The subprograms of the optional wrappers take their pins
      --  explicitly (see Make_Wrapper_Bodies).

      Subp := Current_Subprogram;

      if Present (Subp)
        and then Is_Subprogram (Subp)
        and then Present (First_Formal (Subp))
      then
         Typ := Base_Type (Etype (First_Formal (Subp)));

         if Is_Optional_Wrapper (Typ)
           and then Subp in Optional_Wrapper_Adjust (Typ)
                          | Optional_Wrapper_Equality (Typ)
                          | Optional_Wrapper_Finalize (Typ)
                          | Optional_Wrapper_Move (Typ)
         then
            return False;

         elsif Is_Optional_Wrapper_Access (Typ)
           and then Subp = Optional_Wrapper_Release (Typ)
         then
            return False;
         end if;
      end if;

      return True;
   end Pins_Enabled;

   --------------------
   -- Parent_Subtype --
   --------------------

   function Parent_Subtype (S : Entity_Id) return Entity_Id is
     (if Nkind (Parent (S)) = N_Subtype_Declaration
        and then Is_Entity_Name (Subtype_Indication (Parent (S)))
      then Entity (Subtype_Indication (Parent (S)))
      else Empty);

   ----------------------------
   -- Process_Null_Inclusion --
   ----------------------------

   procedure Process_Null_Inclusion (Ind : Node_Id; Context : Node_Id) is
      function In_Template_Of (E : Entity_Id) return Boolean;
      --  True if the current scope is within the innermost template that
      --  contains E, an entity of a template. The scope stack is not used:
      --  it lacks the enclosing scopes of an instance whose body is being
      --  analyzed (also that of an instance declared in a template).

      --------------------
      -- In_Template_Of --
      --------------------

      function In_Template_Of (E : Entity_Id) return Boolean is
         S : Entity_Id := Scope (E);
      begin
         while not Is_Template_Unit (S) loop
            S := Scope (S);
         end loop;

         return Scope_Within_Or_Same (Current_Scope, S);
      end In_Template_Of;

      function Is_Wrapper_Entity (E : Entity_Id) return Boolean is
        (Is_Optional_Type (E)
          and then (Is_Internal (E) or else Declared_Optional_Type (E) = E));
      --  True if E may replace the subtype mark of a null inclusion. This is
      --  also the case of T, declared by "type T is null or range ..", for
      --  "null or S", S being "not null T". A null inclusion written "null or
      --  T" is an error, already reported in the template.

   --  Start of processing for Process_Null_Inclusion

   begin
      --  In an instance, the copy of a reference to the wrapper of a type of
      --  an enclosing template, whereas the instance is not in that template
      --  but in an instance of it: resolve the name of the type again, which
      --  denotes the type of the enclosing instance.

      if In_Instance
        and then Nkind (Ind) in N_Identifier | N_Expanded_Name
        and then Comes_From_Source (Ind)
        and then Present (Entity (Ind))
        and then Is_Type (Entity (Ind))
        and then Is_Wrapper_Entity (Entity (Ind))
        and then Is_Template_Entity (Entity (Ind))
        and then not In_Template_Of (Entity (Ind))
      then
         Set_Entity (Ind, Empty);
         Set_Etype (Ind, Empty);
      end if;

      if Is_Optional_Wrapper_Reference (Ind) then
         null;

      --  A copy of such a reference whose entity has been reset for a new
      --  analysis (Copy_Separate_Tree, for example of the profile of an
      --  access-to-subprogram parameter): it denotes the wrapper by name.

      elsif Nkind (Ind) in N_Identifier | N_Expanded_Name
        and then not Comes_From_Source (Ind)
        and then No (Entity (Ind))
      then
         --  The itype of null or S is not declared, but its name is unique

         declare
            E : constant Entity_Id := Get_Name_Entity_Id (Chars (Ind));
         begin
            if Present (E)
              and then Is_Itype (E)
              and then Present (Optional_Scalar_Subtype (E))
            then
               Set_Entity (Ind, E);
               Set_Etype (Ind, E);
            else
               Find_Type (Ind);
            end if;
         end;

      --  In an instance, the copy of a reference of the template to the
      --  wrapper of a type declared outside of the generic unit: it is a
      --  global entity, saved in the generic tree (users cannot name it).
      --  It is an entity of an enclosing template if the instance is in the
      --  latter (see above).

      elsif In_Instance
        and then Nkind (Ind) = N_Identifier
        and then Present (Entity (Ind))
        and then Is_Type (Entity (Ind))
        and then Is_Wrapper_Entity (Entity (Ind))
      then
         Rewrite (Ind, New_Occurrence_Of (Entity (Ind), Sloc (Ind)));

      elsif Legal_Null_Inclusion (Ind, Context) then
         Make_Null_Inclusion (Ind, Context);

      --  After an error in a profile (parameter or result subtype), the
      --  null inclusion is ignored, so that the profile still matches the
      --  same subprograms (for example in generic instances).

      elsif Nkind (Context) in N_Access_Function_Definition
                             | N_Function_Specification
                             | N_Parameter_Specification
      then
         null;

      --  After another error, replace the subtype indication by Any_Type to
      --  avoid cascaded errors on the declaration and its uses.

      else
         Rewrite (Ind, New_Occurrence_Of (Any_Type, Sloc (Ind)));
      end if;
   end Process_Null_Inclusion;

   ---------------------------------
   -- Process_Optional_Constraint --
   ---------------------------------

   procedure Process_Optional_Constraint (Ind : Node_Id) is
      Loc    : constant Source_Ptr := Sloc (Ind);
      Mark   : constant Node_Id    := Subtype_Mark (Ind);
      Par    : constant Node_Id    := Parent (Ind);
      Constr : Node_Id;
      Decl   : Node_Id             := Empty;
      S      : Entity_Id;
      V      : Entity_Id;

   begin
      if not Null_Inclusions_Used then
         return;
      end if;

      Find_Type (Mark);

      if not Is_Entity_Name (Mark)
        or else No (Entity (Mark))
        or else not Is_Type (Entity (Mark))
        or else not Is_Optional_Type (Entity (Mark))
      then
         return;
      end if;

      S := Entity (Mark);

      if Nkind (Par) = N_Component_Definition then
         Decl := (if Nkind (Parent (Par)) = N_Component_Declaration
                  then Parent (Par)
                  else Par);

      elsif Nkind (Par) = N_Subtype_Declaration
        or else (Nkind (Par) = N_Object_Declaration
                  and then Nkind (Parent (Par)) /= N_Extended_Return_Statement)
      then
         Decl := Par;
      end if;

      --  Errors: S without the constraint is used, to avoid further errors

      if not Is_Inline_Optional (S)
        and then (Is_Scalar_Constraint (Ind)
                   or else Is_Scalar_Type (Optional_Value_Type (S))
                   or else Has_Predicates (S))
      then
         Error_Msg
           ("constraint is not yet supported for an optional subtype whose "
            & "type is not scalar", Loc);

      elsif Is_Inline_Optional (S) and then not Is_Scalar_Constraint (Ind) then
         return;

      elsif No (Decl) then
         Error_Msg
           ("constraint of an optional subtype is not yet supported in this "
            & "context", Loc);

      else
         --  The subtype mark is not changed, but replaced: in a template, S is
         --  the entity that must be saved for the instances, which process
         --  the constraint again.

         Constr := Constraint (Ind);
         Rewrite (Ind,
           Make_Subtype_Indication (Loc,
             Subtype_Mark =>
               New_Occurrence_Of (Optional_Value_Subtype (S), Sloc (Mark)),
             Constraint   => Constr));

         if Nkind (Par) = N_Component_Definition then
            Set_Null_Inclusion_Present (Par);
         else
            Set_Null_Inclusion_Present (Decl);
         end if;

         Process_Null_Inclusion (Ind, Decl);

         --  Generate, before the declaration X that contains Ind:
         --    subtype XNPS is S;

         --  and restrict it to the scalar subtype declared for Ind. As for
         --  the itype of a scalar constraint, a dynamic predicate is ignored
         --  if that of S is.

         if Has_Predicates (S) and then Is_Optional_Wrapper_Reference (Ind)
         then
            V := Declare_Internal_Subtype
                   (New_Occurrence_Of (S, Loc), Decl, "NPS");
            Set_Optional_Scalar_Subtype
              (V, Optional_Value_Subtype (Entity (Ind)));
            Set_Predicates_Ignored
              (V, Has_Dynamic_Predicate_Aspect (S)
                    and then Predicates_Ignored (S));

            --  The aspect Static_Predicate of S is an error, reported once

            Set_Has_Static_Predicate_Aspect (V, False);
            Rewrite (Ind, New_Occurrence_Of (V, Loc));

         else
            Append_New_Elmt (S, Bypassed_Subtypes);
         end if;

         return;
      end if;

      Rewrite (Ind, New_Copy_Tree (Mark));
   end Process_Optional_Constraint;

   ------------------------
   -- Process_Pin_Region --
   ------------------------

   procedure Process_Pin_Region (N : Node_Id) is
      Is_Decl : constant Boolean :=
        Nkind (N) in N_Object_Declaration
                   | N_Object_Renaming_Declaration
                   | N_Subtype_Declaration;

      Scop : constant Int := Scope_Stack.Last;
      --  The transient scope of N

      Body_Depth : Nat := 0;
      --  Nesting depth of the subprogram bodies being scanned (generated
      --  subprograms, for example finalizers of blocks): their calls count,
      --  their dereferences are in their own regions.

      Derefs : Elist_Id := No_Elist;
      --  The dereferences of the region, outer ones of a name first (this is
      --  also the order in which their pins are removed)

      Reached_Twice : Elist_Id := No_Elist;
      --  The dereferences of the region that are reached more than once by
      --  the traversal: the expander has made a subtree that contains them
      --  a part of two constructs (Relocate_Node of a name that remains in
      --  place, for example the actual of an in out parameter copied into
      --  the predicate check made after the call). They cannot be rewritten
      --  as expressions with actions, whose declarations would then be
      --  elaborated twice: their pins are taken before the construct (see
      --  Pin_All).

      Has_Call : Boolean := False;
      --  Set if the region contains a call that may execute user code

      User_Calls : Nat := 0;
      The_Call   : Node_Id := Empty;
      Call_List  : Elist_Id := No_Elist;
      --  The number of such calls, the first one, and all of them

      function In_Loop (D : Node_Id) return Boolean;
      --  True if dereference D is in a loop of the region (it may then be
      --  evaluated more than once, also for different blocks)

      function In_Fact_Action (D : Node_Id) return Boolean;
      --  True if dereference D is in an action of the region (before or
      --  after N, or in the actions of an expression) that is a check (raise
      --  statement with a condition) or the declaration of a constant of an
      --  elementary type (other than the access types of the optional
      --  wrappers), without call that may execute user code: the reference
      --  it yields dies in the action, but the fact established (the block
      --  exists, its bounds or discriminants) may be relied upon by other
      --  dereferences of the region.

      function In_Sequenced_Operand
        (D : Node_Id;
         K : out Node_Id;
         L : out Node_Id) return Boolean;
      --  True if dereference D reads the pointer of the optional object (its
      --  prefix is the component of a wrapper, not a pointer captured
      --  before) and is in an operand L that contains no call that may
      --  execute user code, and that the language evaluates completely
      --  before the rest of the construct that contains it, which is then
      --  evaluated depending on the value of L: the left operand of a
      --  short-circuit control form (RM 4.5.1(7)), the condition of an if
      --  expression or the selector of a case expression (RM 4.5.7(20/3,
      --  21/3)), and the conditions and selectors of the if, case, exit and
      --  loop statements into which the expander turns such expressions
      --  (RM 5.3(5), 5.4(11), 5.5(9), 5.7(4)). L is of an elementary type
      --  (Boolean or discrete). A membership test is not included: with a
      --  single choice, its operands are evaluated in an arbitrary order.
      --  K is set to the construct, L to the operand.

      --  Elision E5. The references derived from D (the pointer, the
      --  address of a part) are used only for the evaluation of L, whose
      --  value is a copy: they die when the value of L is computed, and no
      --  user code runs while they live (there is no such call in L, and
      --  the calls of the rest of the construct come after L). Unlike the
      --  operands of an operator, evaluated in an arbitrary order (where
      --  the back end may compute an address before a call and read it
      --  after the call, see Is_Read_By_Value), the rest of the construct
      --  depends on the value of L, so no read of L can be moved after it.
      --  This holds only if every other call of the region comes after L
      --  (see Calls_After): the checks that D relies upon are actions made
      --  before the construct, and a call of an operand evaluated in an
      --  arbitrary order with the construct (or captured in an action
      --  before it) may come between them and D.

      function Calls_After
        (D : Node_Id;
         K : Node_Id;
         L : Node_Id) return Boolean;
      --  True if every call of the region that may execute user code (see
      --  Call_List) is evaluated after the reference derived from dereference
      --  D, used only in the action of the region that contains D (a check or
      --  the declaration of an elementary constant), or in L if K is not
      --  Empty (D is in the operand L sequenced before the rest of construct
      --  K, see In_Sequenced_Operand), has died, and after the actions made
      --  for D (its checks, which precede the action or the construct that
      --  contains D): such a call is in an action after the one of D, or in
      --  N if D is in an action before N, or in a part of N evaluated after
      --  L or the action of D (see Evaluated_Before), or in an action after
      --  N.

      function Capture_Value (D : Node_Id) return Boolean;
      --  D is a dereference of N whose value is read by copy (an elementary
      --  value, through components and conversions) as an operand of a
      --  predefined operator or an actual passed by copy, whose evaluation
      --  runs no user code, and exactly one call of the region that may
      --  execute user code may be evaluated after the checks that the read
      --  relies upon and before the read (in another operand or actual: the
      --  order is arbitrary), in N. Then evaluate the read in an action of
      --  the region (after the actions made for N, which include the
      --  checks) and replace it with the constant that holds the value: an
      --  order of evaluation that the language allows (the operand of the
      --  read first), in which no user code runs between the checks and the
      --  read, so D needs no pin (review 8 FP3: V := Y.A (3) + FY (1, 1),
      --  Delete_Root (T, T.Key + Offset (1))). Return True if this is done.

      function Reaches_Region (X : Node_Id) return Boolean;
      --  True if X is in N or in an action of the region (going up from X):
      --  otherwise X is reached through a construct that is not its parent
      --  (a subtree shared by two constructs)

      function In_Null_Check (D : Node_Id) return Boolean;
      --  True if dereference D is in an action of the region that checks
      --  that a value of the access type of an optional wrapper is not null
      --  (the access check of a dereference): the reference dies in the
      --  check, and the dereferences that rely on it check again when they
      --  pin their block (see Pin_Dereference).

      function Is_Null_Check (Nod : Node_Id) return Boolean;
      --  True if Nod is [constraint_error when P = null] with P of the access
      --  type of an optional wrapper

      function In_Copy_In (D : Node_Id) return Boolean;
      --  True if dereference D is in the renaming of an elementary actual
      --  passed by copy for an out or in out formal, used only for the copy
      --  in (see Note_Copy_In_Renaming). The target of the copy back after
      --  the call is a dereference of its own, which may rely on the facts
      --  established before the call (indexes).

      function Insert_Slot_Declaration
        (Slot_Dcl : Node_Id;
         L        : List_Id) return Entity_Id;
      --  Insert Slot_Dcl, the declaration of an object of the access type of
      --  an optional wrapper that holds the pin of a declaration, in L, the
      --  declarative list of the scope whose cleanup removes the pin if the
      --  scope is left by an exception (see Pin_All), and analyze it. The
      --  object is declared first in L, so that it is elaborated whenever
      --  the cleanup runs, unless the access type is declared or frozen in
      --  L: it is then declared after that point, and a Boolean variable,
      --  declared first in L, is set after its elaboration; that variable
      --  is returned (otherwise Empty), and the cleanup tests it.

      Captures_Pinned : Elist_Id := No_Elist;
      --  The objects after whose declaration a pin has been inserted (see
      --  Pin_At_Capture)

      function Pin_At_Capture (D : Node_Id; Slot : Entity_Id) return Boolean;
      --  If the pointer of dereference D is read from an object R that has
      --  captured it in an action of the region (Rnn : constant TNIR := P,
      --  made by the removal of side effects), and the action that follows
      --  the capture dereferences R (a discriminant check, for example),
      --  pin the block right after the capture, with the shape of a pin
      --  made before the construct (see Hoist_Pin), unless that has been
      --  done for R, and return True. A call that may execute user code
      --  between the capture and D could otherwise release the block that
      --  R designates before D pins it (see Verify_Pins).

      procedure Hoist_Pin (D : Node_Id; Slot : Entity_Id);
      --  Evaluate the pointer of dereference D (reached more than once, see
      --  Reached_Twice) and pin the block it designates in the actions
      --  before the construct, and replace it with the pointer

      procedure Pin_All (L : Elist_Id);
      --  Declare the slots of the dereferences of L, rewrite them so that
      --  they pin their blocks, and arrange for the pins to be removed at the
      --  end of the region.

      Call_Unpins : Elist_Id := No_Elist;
      --  Pairs (function call, slot) of the pins to remove after the call
      --  (see Unpin_After_Call)

      function Elementary_Call_Of (D : Node_Id) return Node_Id;
      --  The innermost function call of the region that has D in an actual
      --  if its result is of an elementary type other than an access type,
      --  otherwise Empty

      function In_Copy_Action (D : Node_Id) return Boolean;
      --  True if the innermost action that contains dereference D is the
      --  declaration of a constant made by the compiler, of an elementary
      --  type other than an access type, whose value is a copy of data (it
      --  reads no bound, length or discriminant): no other dereference
      --  relies upon it (review 11, fuzz seed 6100114)

      function Reads_Captured_Pointer (D : Node_Id) return Boolean;
      --  True if the pointer of D (pinned, see Pin_Dereference) is read
      --  from an object that captured it before, not from the optional
      --  object

      procedure Unpin_After_Call (D : Node_Id; Slot : Entity_Id);
      --  D is a pinned dereference whose pin is held in Slot (if other
      --  dereferences share the slot, each of them qualifies too). If D is in
      --  an actual of a function call (the innermost one) whose result is of
      --  an elementary type other than an access type, record that the pin is
      --  to be removed when the call returns (FP1: Set_Len (L, Len (L.Next))
      --  then replaces L in Set_Len without interference). The value of the
      --  call is a copy, which holds no reference into the block; the
      --  reference passed to the function dies when it returns; D is in no
      --  other part of the region (it is not reached twice, not in a loop of
      --  the region, not a fact that other dereferences rely upon), and no
      --  other dereference shares its slot. So no reference derived from D can
      --  be used after the call: the rest of the region may release the block.
      --  (Results of composite types are not included: a result built in place
      --  or returned by reference, or with access parts, may designate a part
      --  of an actual.)

      function Is_Copied_Declaration return Boolean;
      --  N is a renaming or the declaration of an object of an access type:
      --  True if it is the expansion of the declaration of an object that is
      --  a copy of its initial value and that holds no access value, so that
      --  the pins can be removed after it. GNAT turns the declaration of a
      --  String initialized with a concatenation, for example, into a renaming
      --  of the temporary that holds the result (Exp_Ch3.Expand_N_Object_
      --  Declaration). This is a short list on purpose: a pin removed too
      --  late raises Program_Error, one removed too early leaves references
      --  to a released block.

      function Flows_Into_Object (L : Elist_Id) return Boolean;
      --  N is a renaming or the declaration of an object of an access type:
      --  True if the reference of one of the dereferences of L may be held
      --  by the object (it is not only an actual of a function call whose
      --  result is a new object, see Result_May_Refer, or the value of an
      --  allocator)

      procedure Note_Call (C : Node_Id);
      --  Record C, a call that may execute user code

      procedure Scan (Root : Node_Id);
      --  Scan Root for dereferences and calls

      procedure Scan_List (L : List_Id);
      --  Scan the nodes of L

      function Visit (Nod : Node_Id) return Traverse_Result;
      --  Process one node for Scan

      procedure Scan_Nodes is new Traverse_Proc (Visit);

      --------------------------
      -- In_Sequenced_Operand --
      --------------------------

      function In_Sequenced_Operand
        (D : Node_Id;
         K : out Node_Id;
         L : out Node_Id) return Boolean
      is
         Child : Node_Id := D;
         Par   : Node_Id;

      begin
         K := Empty;
         L := Empty;

         if Nkind (Prefix (D)) /= N_Selected_Component
           or else Chars (Selector_Name (Prefix (D))) /=
                     Wrapper_Component_Name
         then
            return False;
         end if;

         loop
            Par := Parent (Child);

            if No (Par) then
               return False;

            elsif (Nkind (Par) in N_And_Then | N_Or_Else
                    and then Child = Left_Opnd (Par))
              or else (Nkind (Par) = N_If_Expression
                        and then Child = First (Expressions (Par)))
              or else (Nkind (Par) = N_Case_Expression
                        and then Child = Expression (Par))
              or else (Nkind (Par) in N_Elsif_Part
                                    | N_Exit_Statement
                                    | N_If_Statement
                                    | N_Iteration_Scheme
                        and then Child = Condition (Par))
              or else (Nkind (Par) = N_Case_Statement
                        and then Child = Expression (Par))
            then
               K := Par;
               L := Child;

               return Present (Etype (Child))
                 and then Is_Elementary_Type (Etype (Child))
                 and then not Has_User_Code_Call (Child);

            --  The root of the region (which may be the construct)

            elsif Par = N then
               return False;
            end if;

            Child := Par;
         end loop;
      end In_Sequenced_Operand;

      -----------------
      -- Calls_After --
      -----------------

      function Calls_After
        (D : Node_Id;
         K : Node_Id;
         L : Node_Id) return Boolean
      is
         type Part is (In_Before, In_N, In_After, Unknown);

         procedure Find (X : Node_Id; P : out Part; Act : out Node_Id);
         --  Set P to the part of the region that contains X, and Act to the
         --  action that contains X if it is in an action

         ----------
         -- Find --
         ----------

         procedure Find (X : Node_Id; P : out Part; Act : out Node_Id) is
            Y : Node_Id := X;
         begin
            P   := Unknown;
            Act := Empty;

            while Present (Y) loop
               if Y = N then
                  P := In_N;
                  return;

               elsif Is_List_Member (Y) then
                  if List_Containing (Y) =
                       Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (Before)
                  then
                     P   := In_Before;
                     Act := Y;
                     return;

                  elsif List_Containing (Y) =
                          Scope_Stack.Table (Scop).Actions_To_Be_Wrapped
                            (After)
                  then
                     P   := In_After;
                     Act := Y;
                     return;
                  end if;
               end if;

               Y := Parent (Y);
            end loop;
         end Find;

         --  Local variables

         C_Act    : Node_Id;
         C_P      : Part;
         D_Act    : Node_Id;
         Last_Use : Node_Id;
         D_P   : Part;
         Elmt  : Elmt_Id;
         M     : Node_Id;
         OK    : Boolean;

      --  Start of processing for Calls_After

      begin
         Find (D, D_P, D_Act);

         --  The node after which the reference derived from D is no longer
         --  used: L, or the action of N that contains D

         if Present (L) then
            Last_Use := L;
         else
            Last_Use := D;
            while Present (Last_Use)
              and then Last_Use /= N
              and then not (Is_List_Member (Last_Use)
                             and then (Nkind (Last_Use) not in N_Subexpr
                                        or else Nkind (Last_Use) in
                                                  N_Procedure_Call_Statement
                                                | N_Raise_xxx_Error))
            loop
               Last_Use := Parent (Last_Use);
            end loop;

            if Last_Use = N then
               Last_Use := Empty;
            end if;
         end if;

         if D_P = Unknown or else No (Call_List) then
            return D_P /= Unknown;
         end if;

         Elmt := First_Elmt (Call_List);
         while Present (Elmt) loop
            Find (Node (Elmt), C_P, C_Act);

            case C_P is
               when In_After =>
                  OK := D_P /= In_After;

                  --  An action after the one of D, or in the same action
                  --  after the member that contains D

                  if D_P = In_After and then C_Act = D_Act then
                     OK := Present (Last_Use)
                       and then Evaluated_Before (Last_Use, Node (Elmt));

                  elsif D_P = In_After then
                     M := Next (D_Act);
                     while Present (M) loop
                        if M = C_Act then
                           OK := True;
                           exit;
                        end if;

                        Next (M);
                     end loop;
                  end if;

               when In_Before =>
                  OK := False;

                  --  In the same action (a loop, for example): after the
                  --  member of the action that contains D

                  if D_P = In_Before and then C_Act = D_Act then
                     OK := Present (Last_Use)
                       and then Evaluated_Before (Last_Use, Node (Elmt));

                  elsif D_P = In_Before then
                     M := Next (D_Act);
                     while Present (M) loop
                        if M = C_Act then
                           OK := True;
                           exit;
                        end if;

                        Next (M);
                     end loop;
                  end if;

               when In_N =>
                  OK := D_P = In_Before
                    or else (D_P = In_N
                              and then Present (Last_Use)
                              and then Evaluated_Before
                                         (Last_Use, Node (Elmt)));

               when Unknown =>
                  OK := False;
            end case;

            --  A call that has the use of the reference in an actual: its
            --  body runs once its actuals have been evaluated, after the
            --  reference has died (review 11, fuzz seed 6100114: the value
            --  of X.K captured for the operand of an if expression that is
            --  an actual of F, in P (X, F ((if C then 3 else X.K))), P
            --  releasing X)

            if not OK
              and then Present (Last_Use)
              and then Nkind (Node (Elmt)) in N_Function_Call
                                            | N_Procedure_Call_Statement
              and then Is_Ancestor_Node (Node (Elmt), Last_Use)
              and then not Is_Ancestor_Node (Name (Node (Elmt)), Last_Use)
            then
               OK := True;
            end if;

            if not OK then
               return False;
            end if;

            Next_Elmt (Elmt);
         end loop;

         return True;
      end Calls_After;

      -------------------
      -- Capture_Value --
      -------------------

      function Capture_Value (D : Node_Id) return Boolean is
         Loc   : constant Source_Ptr := Sloc (D);
         Cnt   : Nat := 0;
         E     : Node_Id := D;
         Elmt  : Elmt_Id;
         Par   : Node_Id;
         Svg   : constant Suppress_Record := Scope_Suppress;
         Tmp   : Entity_Id;
         X     : Node_Id;

      begin
         if No (Call_List) or else not Is_Pinnable_Dereference (D) then
            return False;
         end if;

         --  The value read: the first node of an elementary type going up
         --  through components (the reference is used only to read it)

         loop
            Par := Parent (E);

            if No (Par) then
               return False;

            elsif Nkind (Par) in N_Indexed_Component
                               | N_Selected_Component
              and then E = Prefix (Par)
            then
               E := Par;

            else
               exit;
            end if;

            exit when Present (Etype (E))
              and then Is_Elementary_Type (Etype (E))
              and then not Is_Access_Type (Etype (E));
         end loop;

         if No (Etype (E))
           or else not Is_Elementary_Type (Etype (E))
           or else Is_Access_Type (Etype (E))
           or else Has_User_Code_Call (E)
         then
            return False;
         end if;

         --  Its context, up to N, is evaluated unconditionally: operands of
         --  predefined operators, conversions, actuals passed by copy

         X := E;
         loop
            Par := Parent (X);

            if No (Par) then
               return False;
            end if;

            exit when Par = N;

            case Nkind (Par) is
               when N_Op =>
                  if Present (Entity (Par))
                    and then Ekind (Entity (Par)) /= E_Operator
                    and then not Is_Intrinsic_Subprogram (Entity (Par))
                  then
                     return False;
                  end if;

               when N_Qualified_Expression
                  | N_Type_Conversion
               =>
                  null;

               when N_Parameter_Association =>
                  null;

               when N_Function_Call =>
                  if X = Name (Par) then
                     return False;
                  end if;

                  declare
                     A : Node_Id := First_Actual (Par);
                     F : Entity_Id := Empty;
                  begin
                     if Is_Entity_Name (Name (Par))
                       and then Is_Overloadable (Entity (Name (Par)))
                     then
                        F := First_Formal (Entity (Name (Par)));
                     end if;

                     while Present (A) and then Present (F) loop
                        exit when A = X
                          or else (Nkind (Parent (A)) =
                                     N_Parameter_Association
                                    and then Parent (A) = X);
                        Next_Actual (A);
                        Next_Formal (F);
                     end loop;

                     if No (F) or else No (A) or else not Is_Passed_By_Copy (F)
                     then
                        return False;
                     end if;
                  end;

               when others =>
                  return False;
            end case;

            X := Par;
         end loop;

         --  N itself: the expression of an assignment, of a declaration, an
         --  actual passed by copy of a procedure call

         case Nkind (N) is
            when N_Assignment_Statement =>
               if X /= Expression (N) then
                  return False;
               end if;

            when N_Object_Declaration =>
               if X /= Expression (N) then
                  return False;
               end if;

            when N_Procedure_Call_Statement =>
               declare
                  A : Node_Id := First_Actual (N);
                  F : Entity_Id := Empty;
               begin
                  if Is_Entity_Name (Name (N))
                    and then Is_Overloadable (Entity (Name (N)))
                  then
                     F := First_Formal (Entity (Name (N)));
                  end if;

                  while Present (A) and then Present (F) loop
                     exit when A = X
                       or else (Nkind (Parent (A)) = N_Parameter_Association
                                 and then Parent (A) = X);
                     Next_Actual (A);
                     Next_Formal (F);
                  end loop;

                  if No (F) or else No (A) or else not Is_Passed_By_Copy (F)
                  then
                     return False;
                  end if;
               end;

            when others =>
               return False;
         end case;

         --  The calls that may come before the read: exactly one, in N (the
         --  calls of the actions before N come before the read anyway, but
         --  maybe after its checks)

         Elmt := First_Elmt (Call_List);
         while Present (Elmt) loop
            if not Evaluated_Before (E, Node (Elmt)) then
               if not Is_Ancestor_Node (N, Node (Elmt)) then
                  return False;
               end if;

               Cnt := Cnt + 1;
            end if;

            Next_Elmt (Elmt);
         end loop;

         if Cnt /= 1 then
            return False;
         end if;

         --  Generate, at the end of the actions before N:
         --    Tmp : constant T := E;

         Tmp := Make_Temporary (Loc, 'V');

         declare
            Decl : constant Node_Id :=
              Make_Object_Declaration (Loc,
                Defining_Identifier => Tmp,
                Constant_Present    => True,
                Object_Definition   => New_Occurrence_Of (Etype (E), Loc),
                Expression          => Relocate_Node (E));
         begin
            Rewrite (E, New_Occurrence_Of (Tmp, Loc));
            Scope_Suppress.Suppress := (others => True);
            Store_Before_Actions_In_Scope (New_List (Decl));
            Scope_Suppress := Svg;
            Analyze (E, Suppress => All_Checks);
         end;

         return True;
      end Capture_Value;

      --------------------
      -- Reaches_Region --
      --------------------

      function Reaches_Region (X : Node_Id) return Boolean is
         Y : Node_Id := X;
      begin
         while Present (Y) loop
            if Y = N then
               return True;

            --  Its parent does not hold it

            elsif Present (Parent (Y))
              and then not (Is_List_Member (Y)
                             and then List_Containing (Y) in
                                        Scope_Stack.Table (Scop).
                                          Actions_To_Be_Wrapped (Before)
                                      | Scope_Stack.Table (Scop).
                                          Actions_To_Be_Wrapped (After))
              and then not Is_Child_Of (Y, Parent (Y))
            then
               return False;

            elsif Is_List_Member (Y)
              and then List_Containing (Y) in
                         Scope_Stack.Table (Scop).Actions_To_Be_Wrapped
                           (Before)
                       | Scope_Stack.Table (Scop).Actions_To_Be_Wrapped
                           (After)
            then
               return True;
            end if;

            Y := Parent (Y);
         end loop;

         return False;
      end Reaches_Region;

      -------------------
      -- In_Null_Check --
      -------------------

      function In_Null_Check (D : Node_Id) return Boolean is
         P : Node_Id := D;

      begin
         while Present (P) and then P /= N loop
            if Nkind (P) in N_Raise_xxx_Error then
               return Is_Null_Check (P) and then not Has_User_Code_Call (P);

            elsif Nkind (P) not in N_Subexpr then
               return False;
            end if;

            P := Parent (P);
         end loop;

         return False;
      end In_Null_Check;

      -------------------
      -- Is_Null_Check --
      -------------------

      function Is_Null_Check (Nod : Node_Id) return Boolean is
         Cond : constant Node_Id := Condition (Nod);
      begin
         return Nkind (Nod) = N_Raise_Constraint_Error
           and then Present (Cond)
           and then Nkind (Cond) = N_Op_Eq
           and then Nkind (Right_Opnd (Cond)) = N_Null
           and then Present (Etype (Left_Opnd (Cond)))
           and then Is_Access_Type (Etype (Left_Opnd (Cond)))
           and then Is_Optional_Wrapper_Access
                      (Base_Type (Etype (Left_Opnd (Cond))));
      end Is_Null_Check;

      ----------------
      -- In_Copy_In --
      ----------------

      function In_Copy_In (D : Node_Id) return Boolean is
         P : Node_Id := D;

      begin
         if No (Copy_In_Renamings) then
            return False;
         end if;

         while Present (P) and then P /= N loop
            if Nkind (P) = N_Object_Renaming_Declaration then
               return Contains (Copy_In_Renamings, Defining_Identifier (P));
            end if;

            P := Parent (P);
         end loop;

         return False;
      end In_Copy_In;

      --------------------
      -- In_Fact_Action --
      --------------------

      function In_Fact_Action (D : Node_Id) return Boolean is
         function Is_Action (P : Node_Id) return Boolean;
         --  True if P is a member of a list of actions

         ---------------
         -- Is_Action --
         ---------------

         function Is_Action (P : Node_Id) return Boolean is
            L   : List_Id;
            Par : Node_Id;

         begin
            if not Is_List_Member (P) then
               return False;
            end if;

            L   := List_Containing (P);
            Par := Parent (P);

            if L in Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (Before)
                  | Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (After)
            then
               return True;

            --  A check or a declaration made by the compiler in a list of
            --  statements of the region (the body of a loop into which N or
            --  an action has been expanded, for example)

            elsif P /= N
              and then not Comes_From_Source (P)
              and then Nkind (P) in N_Assignment_Statement
                                  | N_Object_Declaration
                                  | N_Raise_xxx_Error
              and then Reaches_Region (P)
            then
               return True;
            end if;

            case Nkind (Par) is
               when N_And_Then
                  | N_Case_Expression_Alternative
                  | N_Expression_With_Actions
                  | N_Or_Else
               =>
                  return L = Actions (Par);

               when N_If_Expression =>
                  return L in Then_Actions (Par) | Else_Actions (Par);

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  return L = Condition_Actions (Par);

               when others =>
                  return False;
            end case;
         end Is_Action;

         --  Local variables

         P : Node_Id := D;
         T : Entity_Id;

      --  Start of processing for In_Fact_Action

      begin
         while Present (P) and then P /= N loop
            if Is_Action (P) then
               if Nkind (P) in N_Raise_xxx_Error then
                  return not Is_Null_Check (P)
                    and then not Has_User_Code_Call (P);

               elsif Nkind (P) = N_Object_Declaration
                 and then Constant_Present (P)
                 and then Present (Expression (P))
               then
                  T := Etype (Defining_Identifier (P));

                  return Present (T)
                    and then Is_Elementary_Type (T)
                    and then not (Is_Access_Type (T)
                                   and then Is_Optional_Wrapper_Access
                                              (Base_Type (T)))
                    and then not Has_User_Code_Call (P);

               --  The copy of an elementary value read from the block into
               --  an object made by the compiler (a component of an
               --  aggregate built in place, for example)

               elsif Nkind (P) = N_Assignment_Statement
                 and then not Comes_From_Source (P)
                 and then Is_Ancestor_Node (Expression (P), D)
               then
                  T := Etype (Expression (P));

                  return Present (T)
                    and then Is_Elementary_Type (T)
                    and then not Is_Access_Type (T)
                    and then not Has_User_Code_Call (P);
               end if;

               return False;
            end if;

            P := Parent (P);
         end loop;

         return False;
      end In_Fact_Action;

      -------------
      -- In_Loop --
      -------------

      function In_Loop (D : Node_Id) return Boolean is
         P : Node_Id := Parent (D);

      begin
         while Present (P) and then P /= N loop
            if Nkind (P) = N_Loop_Statement then
               return True;

            elsif Is_List_Member (P)
              and then List_Containing (P) in
                         Scope_Stack.Table (Scop).Actions_To_Be_Wrapped
                           (Before)
                       | Scope_Stack.Table (Scop).Actions_To_Be_Wrapped
                           (After)
            then
               return False;
            end if;

            P := Parent (P);
         end loop;

         return False;
      end In_Loop;

      -----------------------------
      -- Insert_Slot_Declaration --
      -----------------------------

      function Insert_Slot_Declaration
        (Slot_Dcl : Node_Id;
         L        : List_Id) return Entity_Id
      is
         Loc   : constant Source_Ptr := Sloc (Slot_Dcl);
         Ptr   : constant Entity_Id  :=
           Entity (Object_Definition (Slot_Dcl));
         Guard : Entity_Id;
         Last  : Node_Id := Empty;

         procedure Note_Member (X : Node_Id);
         --  If X is in a member of L, record that member in Last if it comes
         --  after the member recorded there

         -----------------
         -- Note_Member --
         -----------------

         procedure Note_Member (X : Node_Id) is
            M   : Node_Id := X;
            Cur : Node_Id;
         begin
            while Present (M)
              and then not (Is_List_Member (M)
                             and then List_Containing (M) = L)
            loop
               M := Parent (M);
            end loop;

            if No (M) then
               return;

            elsif No (Last) then
               Last := M;

            --  Keep the later of Last and M

            else
               Cur := Next (Last);
               while Present (Cur) loop
                  if Cur = M then
                     Last := M;
                     exit;
                  end if;

                  Next (Cur);
               end loop;
            end if;
         end Note_Member;

      --  Start of processing for Insert_Slot_Declaration

      begin
         Note_Member (Parent (Ptr));

         if Present (Freeze_Node (Ptr)) then
            Note_Member (Freeze_Node (Ptr));
         end if;

         if No (Last) then
            Prepend_To (L, Slot_Dcl);
            Analyze (Slot_Dcl, Suppress => All_Checks);
            return Empty;
         end if;

         --  Generate:
         --    Guard : Boolean := False;          --  first in L
         --    ...
         --    <Last>
         --    Slot : TNIR := null;
         --    Guard := True;

         Guard := Make_Temporary (Loc, 'G');

         declare
            Guard_Dcl : constant Node_Id :=
              Make_Object_Declaration (Loc,
                Defining_Identifier => Guard,
                Object_Definition   =>
                  New_Occurrence_Of (Standard_Boolean, Loc),
                Expression          =>
                  New_Occurrence_Of (Standard_False, Loc));
            Set_Guard : constant Node_Id :=
              Make_Assignment_Statement (Loc,
                Name       => New_Occurrence_Of (Guard, Loc),
                Expression => New_Occurrence_Of (Standard_True, Loc));
         begin
            Prepend_To (L, Guard_Dcl);
            Analyze (Guard_Dcl, Suppress => All_Checks);
            Set_Address_Taken (Guard);
            Set_Current_Value (Guard, Empty);

            Insert_After (Last, Slot_Dcl);
            Analyze (Slot_Dcl, Suppress => All_Checks);

            Insert_After (Slot_Dcl, Set_Guard);
            Analyze (Set_Guard, Suppress => All_Checks);
         end;

         return Guard;
      end Insert_Slot_Declaration;

      --------------------
      -- Pin_At_Capture --
      --------------------

      function Pin_At_Capture (D : Node_Id; Slot : Entity_Id) return Boolean
      is
         P    : constant Node_Id := Prefix (D);
         Loc  : constant Source_Ptr := Sloc (D);
         Decl : Node_Id;
         Expr : Node_Id;
         Nxt  : Node_Id;
         R    : Entity_Id;
         Svg  : constant Suppress_Record := Scope_Suppress;

         function Derefs_R (Nod : Node_Id) return Traverse_Result;
         --  Abandon at a dereference of R

         function Derefs_R (Nod : Node_Id) return Traverse_Result is
         begin
            if Nkind (Nod) = N_Explicit_Dereference
              and then Is_Entity_Name (Prefix (Nod))
              and then Entity (Prefix (Nod)) = R
            then
               return Abandon;
            end if;

            return OK;
         end Derefs_R;

         function Search is new Traverse_Func (Derefs_R);

      begin
         if not Is_Entity_Name (P)
           or else No (Entity (P))
           or else Ekind (Entity (P)) /= E_Constant
           or else Comes_From_Source (Entity (P))
           or else In_Loop (D)
         then
            return False;
         end if;

         R    := Entity (P);
         Decl := Parent (R);

         if Nkind (Decl) /= N_Object_Declaration
           or else not Is_List_Member (Decl)
           or else No (Expression (Decl))
           or else not Reaches_Region (Decl)
         then
            return False;
         end if;

         Expr := Expression (Decl);
         while Nkind (Expr) in N_Qualified_Expression
                             | N_Type_Conversion
                             | N_Unchecked_Type_Conversion
         loop
            Expr := Expression (Expr);
         end loop;

         if Nkind (Expr) /= N_Selected_Component
           or else Chars (Selector_Name (Expr)) /= Wrapper_Component_Name
         then
            return False;
         end if;

         if Present (Captures_Pinned) and then Contains (Captures_Pinned, R)
         then
            Set_Deref_State (D, Pinned, Slot);
            return True;
         end if;

         Nxt := Next (Decl);

         if No (Nxt)
           or else Nkind (Nxt) /= N_Raise_Constraint_Error
           or else No (Condition (Nxt))
           or else Search (Condition (Nxt)) /= Abandon
         then
            return False;
         end if;

         --  Generate, after the capture:
         --    [constraint_error when R = null]
         --    if R /= Slot then
         --       if Slot /= null then
         --          Raise_In_Use;
         --       end if;
         --       Pin (R.all'Address);
         --       Slot := R;
         --    end if;

         declare
            Stmts : constant List_Id := New_List (
              Make_If_Statement (Loc,
                Condition       =>
                  Make_Op_Ne (Loc,
                    Left_Opnd  => New_Occurrence_Of (R, Loc),
                    Right_Opnd => New_Occurrence_Of (Slot, Loc)),
                Then_Statements => New_List (
                  Make_If_Statement (Loc,
                    Condition       =>
                      Make_Op_Ne (Loc,
                        Left_Opnd  => New_Occurrence_Of (Slot, Loc),
                        Right_Opnd => Make_Null (Loc)),
                    Then_Statements => New_List (
                      Make_Procedure_Call_Statement (Loc,
                        Name =>
                          New_Occurrence_Of (RTE (RE_Raise_In_Use), Loc)))),
                  Make_Procedure_Call_Statement (Loc,
                    Name                   =>
                      New_Occurrence_Of (RTE (RE_Pin), Loc),
                    Parameter_Associations => New_List (
                      Make_Block_Address (New_Occurrence_Of (R, Loc)))),
                  Make_Assignment_Statement (Loc,
                    Name       => New_Occurrence_Of (Slot, Loc),
                    Expression => New_Occurrence_Of (R, Loc)))));
         begin
            --  (unconditional, see Pin_Dereference)

            Prepend_To (Stmts,
              Make_Raise_Constraint_Error (Loc,
                Condition =>
                  Make_Op_Eq (Loc,
                    Left_Opnd  => New_Occurrence_Of (R, Loc),
                    Right_Opnd => Make_Null (Loc)),
                Reason    => CE_Access_Check_Failed));

            Scope_Suppress.Suppress := (others => True);
            Insert_List_After_And_Analyze (Decl, Stmts);
            Scope_Suppress := Svg;
         end;

         Append_New_Elmt (R, Captures_Pinned);
         Set_Deref_State (D, Pinned, Slot);
         return True;
      end Pin_At_Capture;

      ---------------
      -- Hoist_Pin --
      ---------------

      procedure Hoist_Pin (D : Node_Id; Slot : Entity_Id) is
         P     : constant Node_Id    := Prefix (D);
         Loc   : constant Source_Ptr := Sloc (D);
         Ptr   : constant Entity_Id  := Base_Type (Etype (P));
         Tmp   : constant Entity_Id  := Make_Temporary (Loc, 'P');
         Stmts : List_Id;
         Svg   : constant Suppress_Record := Scope_Suppress;

      begin
         Stmts := New_List (
           Make_Procedure_Call_Statement (Loc,
             Name                   => New_Occurrence_Of (RTE (RE_Pin), Loc),
             Parameter_Associations => New_List (
               Make_Block_Address (New_Occurrence_Of (Tmp, Loc)))),
           Make_Assignment_Statement (Loc,
             Name       => New_Occurrence_Of (Slot, Loc),
             Expression => New_Occurrence_Of (Tmp, Loc)));

         --  As for a shared slot (see Pin_Dereference)

         Prepend_To (Stmts,
           Make_If_Statement (Loc,
             Condition       =>
               Make_Op_Ne (Loc,
                 Left_Opnd  => New_Occurrence_Of (Slot, Loc),
                 Right_Opnd => Make_Null (Loc)),
             Then_Statements => New_List (
               Make_Procedure_Call_Statement (Loc,
                 Name =>
                   New_Occurrence_Of (RTE (RE_Raise_In_Use), Loc)))));

         Stmts := New_List (
           Make_If_Statement (Loc,
             Condition       =>
               Make_Op_Ne (Loc,
                 Left_Opnd  => New_Occurrence_Of (Tmp, Loc),
                 Right_Opnd => New_Occurrence_Of (Slot, Loc)),
             Then_Statements => Stmts));

         --  The access check is unconditional (see Pin_Dereference)

         Prepend_To (Stmts,
           Make_Raise_Constraint_Error (Loc,
             Condition =>
               Make_Op_Eq (Loc,
                 Left_Opnd  => New_Occurrence_Of (Tmp, Loc),
                 Right_Opnd => Make_Null (Loc)),
             Reason    => CE_Access_Check_Failed));

         Prepend_To (Stmts,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Tmp,
             Constant_Present    => True,
             Object_Definition   => New_Occurrence_Of (Ptr, Loc),
             Expression          => Relocate_Node (P)));

         --  The pin must precede the actions that the dereference may rely
         --  upon (its checks, see Verify_Pins) if a call that may execute
         --  user code comes between them and the construct: the statements
         --  are inserted before the first action of the region that refers
         --  to the pointer or may execute user code, if the pointer is read
         --  from an object declared before them (otherwise its evaluation
         --  may rely on such actions too, and the statements come last).

         declare
            Acts  : constant List_Id :=
              Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (Before);
            Ptr_N : constant Node_Id := Expression (First (Stmts));
            Obj   : Node_Id := Ptr_N;
            M     : Node_Id;
            Where : Node_Id := Empty;

            function Refers (Nod : Node_Id) return Traverse_Result;
            --  Abandon if Nod denotes the pointer

            function Refers (Nod : Node_Id) return Traverse_Result is
            begin
               if Nkind (Nod) = N_Selected_Component
                 and then Same_Name (Nod, Ptr_N)
               then
                  return Abandon;
               end if;

               return OK;
            end Refers;

            function Search is new Traverse_Func (Refers);

         begin
            while Nkind (Obj) = N_Selected_Component loop
               Obj := Prefix (Obj);
            end loop;

            if Is_Entity_Name (Obj)
              and then Present (Entity (Obj))
              and then Is_Object (Entity (Obj))
              and then Nkind (Ptr_N) = N_Selected_Component
              and then not Is_Empty_List (Acts)
            then
               M := First (Acts);
               while Present (M) loop
                  if Has_User_Code_Call (M) or else Search (M) = Abandon then
                     Where := M;
                     exit;
                  end if;

                  Next (M);
               end loop;

               --  Not before the declaration of the object

               if Present (Where) then
                  M := Where;
                  while Present (M) loop
                     if M = Parent (Entity (Obj)) then
                        Where := Empty;
                        exit;
                     end if;

                     Next (M);
                  end loop;
               end if;
            end if;

            Rewrite (P, New_Occurrence_Of (Tmp, Loc));

            Scope_Suppress.Suppress := (others => True);

            if Present (Where) then
               Insert_List_Before_And_Analyze (Where, Stmts);
            else
               Store_Before_Actions_In_Scope (Stmts);
            end if;

            Scope_Suppress := Svg;
         end;

         Analyze (P, Suppress => All_Checks);
         Set_Deref_State (D, Pinned, Slot);
      end Hoist_Pin;

      ----------------------
      -- Unpin_After_Call --
      ----------------------

      function Elementary_Call_Of (D : Node_Id) return Node_Id is
         Child : Node_Id := D;
         Par   : Node_Id;

      begin
         loop
            Par := Parent (Child);

            --  (Also through the component association of an aggregate: the
            --  value of the component is copied into the aggregate, a new
            --  object, fuzz seed 4015296: P (X.Items, F (Leaf'(K => 1,
            --  S => X.Items (1).S))))

            --  (Also from the declaration of a constant that copies an
            --  elementary value in the actions of an expression, to that
            --  expression: see In_Copy_Action)

            if Present (Par)
              and then Nkind (Par) = N_Object_Declaration
              and then Is_List_Member (Par)
              and then Nkind (Parent (Par)) = N_Expression_With_Actions
              and then List_Containing (Par) = Actions (Parent (Par))
              and then In_Copy_Action (D)
            then
               Par := Parent (Par);
            end if;

            if No (Par)
              or else Par = N
              or else (Nkind (Par) not in N_Subexpr | N_Parameter_Association
                        and then not
                          (Nkind (Par) = N_Component_Association
                            and then Child = Expression (Par)
                            and then Nkind (Parent (Par)) in
                                       N_Aggregate | N_Extension_Aggregate
                                     | N_Delta_Aggregate))
              or else Nkind (Par) = N_Procedure_Call_Statement
            then
               return Empty;

            elsif Nkind (Par) = N_Function_Call and then Child /= Name (Par)
            then
               exit;
            end if;

            Child := Par;
         end loop;

         --  (an elementary result other than an access value, or a result
         --  of a nonlimited composite type that cannot designate a part of
         --  an actual: a copy, Set_L (L, Id (L.Next)), review 8)

         if not Is_Entity_Name (Name (Par))
           or else No (Etype (Par))
           or else Is_Access_Type (Etype (Par))
           or else (not Is_Elementary_Type (Etype (Par))
                     and then (Is_Limited_Type (Etype (Par))
                                or else Result_May_Refer (Par)))
         then
            return Empty;
         end if;

         return Par;
      end Elementary_Call_Of;

      function In_Copy_Action (D : Node_Id) return Boolean is
         P     : Node_Id := D;
         Found : Boolean := False;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for a bound, a length or a discriminant

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if (Nkind (Nod) = N_Attribute_Reference
                 and then Get_Attribute_Id (Attribute_Name (Nod)) in
                            Attribute_First
                          | Attribute_Last
                          | Attribute_Length
                          | Attribute_Range
                          | Attribute_Range_Length)
              or else (Nkind (Nod) = N_Selected_Component
                        and then Present (Entity (Selector_Name (Nod)))
                        and then Ekind (Entity (Selector_Name (Nod))) =
                                   E_Discriminant)
            then
               Found := True;
               return Abandon;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

      begin
         while Present (P) and then P /= N and then not Is_List_Member (P)
         loop
            P := Parent (P);
         end loop;

         if No (P)
           or else Nkind (P) /= N_Object_Declaration
           or else not Constant_Present (P)
           or else No (Expression (P))
           or else Comes_From_Source (Defining_Identifier (P))
           or else No (Etype (Defining_Identifier (P)))
           or else not Is_Elementary_Type (Etype (Defining_Identifier (P)))
           or else Is_Access_Type (Etype (Defining_Identifier (P)))
         then
            return False;
         end if;

         Search (Expression (P));
         return not Found;
      end In_Copy_Action;

      function Reads_Captured_Pointer (D : Node_Id) return Boolean is
         P : Node_Id := Prefix (D);
      begin
         if Nkind (P) = N_Expression_With_Actions
           and then Nkind (First (Actions (P))) = N_Object_Declaration
         then
            P := Expression (First (Actions (P)));
         end if;

         return Is_Entity_Name (P);
      end Reads_Captured_Pointer;

      procedure Unpin_After_Call (D : Node_Id; Slot : Entity_Id) is
         Par : constant Node_Id := Elementary_Call_Of (D);

      begin
         if No (Par) then
            return;
         end if;

         --  Record the pair (call, slot)

         Append_New_Elmt (Par, Call_Unpins);
         Append_Elmt (Slot, Call_Unpins);
      end Unpin_After_Call;

      -----------------------
      -- Flows_Into_Object --
      -----------------------

      function Flows_Into_Object (L : Elist_Id) return Boolean is
         Elmt  : Elmt_Id;
         Child : Node_Id;
         Par   : Node_Id;
         Flows : Boolean;

      begin
         Elmt := First_Elmt (L);
         while Present (Elmt) loop
            Child := Node (Elmt);
            Flows := True;

            while Child /= N loop
               Par := Parent (Child);

               --  A dereference in an action of the region, outside N:
               --  it flows only into an action that declares a renaming
               --  or an object of an access type (which N may designate,
               --  for example the iterator object of a loop)

               if No (Par) then
                  Flows := False;
                  exit;

               elsif Is_List_Member (Child)
                 and then Nkind (Par) not in N_Subexpr
                 and then (Nkind (Child) = N_Object_Renaming_Declaration
                            or else
                              (Nkind (Child) = N_Object_Declaration
                                and then Present
                                           (Etype (Defining_Identifier
                                                     (Child)))
                                and then Is_Access_Type
                                           (Etype (Defining_Identifier
                                                     (Child)))))
               then
                  exit;

               elsif Nkind (Child) = N_Allocator
                 or else (Nkind (Par) = N_Function_Call
                           and then Child /= Name (Par)
                           and then not Result_May_Refer (Par))
               then
                  Flows := False;
                  exit;
               end if;

               Child := Par;
            end loop;

            if Flows then
               return True;
            end if;

            Next_Elmt (Elmt);
         end loop;

         return False;
      end Flows_Into_Object;

      ---------------------------
      -- Is_Copied_Declaration --
      ---------------------------

      function Is_Copied_Declaration return Boolean is
         Decl : constant Node_Id   := Original_Node (N);
         Id   : constant Entity_Id := Defining_Identifier (N);
         Typ  : Entity_Id;

      begin
         --  A renaming in the source is not in the list: it does not copy

         if Nkind (Decl) /= N_Object_Declaration
           or else not Comes_From_Source (Decl)
           or else Aliased_Present (Decl)
           or else No (Etype (Id))
         then
            return False;
         end if;

         --  An address clause may give the object the storage of a part of the
         --  optional object

         if Present (Address_Clause (Id))
           or else Has_Aspect (Id, Aspect_Address)
           or else Present (Following_Address_Clause (N))
         then
            return False;
         end if;

         Typ := Etype (Id);

         if Is_Array_Type (Typ) then
            Typ := Component_Type (Typ);
         end if;

         return Is_Scalar_Type (Typ);
      end Is_Copied_Declaration;

      -------------
      -- Pin_All --
      -------------

      procedure Pin_All (L : Elist_Id) is
         Elmt     : Elmt_Id;
         Encl     : Node_Id;
         Loc      : Source_Ptr;
         Slot     : Entity_Id;
         Shared   : Elist_Id := No_Elist;
         Slot_Dcl : Node_Id;
         Slots    : Elist_Id := No_Elist;
         Unpinned  : Elist_Id := New_Elmt_List;
         Unpins    : List_Id;
         Bad_Slots : constant Elist_Id := New_Elmt_List;
         With_Exc : Boolean;
         Outer    : Boolean;
         Encl_Id  : Entity_Id := Empty;

      begin
         --  For a declaration in the declarative part of a block or body,
         --  the pins are also removed by the cleanup of that scope if it is
         --  left by an exception (see Declaration_Pin_Cleanups): the slots
         --  are then declared at the start of the declarative part, so that
         --  they are initialized whenever the cleanup runs.

         --  A declaration elsewhere (in a statement list, which the front
         --  end wraps in a block with the statements that follow it, in a
         --  package nested in a subprogram, or in the declarative part of a
         --  package body nested in a subprogram) is in the scope of the
         --  innermost enclosing block or body, whose cleanup runs when it
         --  is left by an exception propagated by the declaration (that
         --  exception is not handled by the handlers of that block or body
         --  before: it propagates out of the declarative part, or out of
         --  the wrapping block, or out of the package). The slots are then
         --  declared at the start of the declarative part of that block or
         --  body, in its scope. A declaration at library level has no such
         --  scope (the elaboration of the program fails).

         With_Exc := False;
         Outer    := False;

         if Is_Decl and then Is_List_Member (N) then
            Encl := Parent (N);
            With_Exc :=
              Nkind (Encl) in N_Block_Statement
                            | N_Entry_Body
                            | N_Subprogram_Body
                            | N_Task_Body
                and then List_Containing (N) = Declarations (Encl);

            --  A declaration in a list that is not attached to a construct
            --  yet: the declarations made for the contract of a subprogram
            --  body (for example the capture of the value of the expression
            --  of a Subprogram_Variant aspect), which become declarations of
            --  that body (see Contracts.Expand_Subprogram_Contract), whose
            --  scope is the enclosing scope of the region

            if not With_Exc
              and then No (Encl)
              and then Scop > Scope_Stack.First
              and then Ekind (Scope_Stack.Table (Scop - 1).Entity) in
                         E_Entry | E_Function | E_Procedure
            then
               With_Exc := True;
            end if;

            if not With_Exc then
               while Present (Encl)
                 and then Nkind (Encl) not in N_Block_Statement
                                            | N_Entry_Body
                                            | N_Subprogram_Body
                                            | N_Task_Body
               loop
                  Encl := Parent (Encl);
               end loop;

               if Present (Encl) then
                  if Nkind (Encl) = N_Block_Statement then
                     if Present (Identifier (Encl))
                       and then Is_Entity_Name (Identifier (Encl))
                     then
                        Encl_Id := Entity (Identifier (Encl));
                     end if;
                  else
                     Encl_Id := Unique_Defining_Entity (Encl);
                  end if;

                  Outer := Present (Encl_Id);
               end if;
            end if;
         end if;

         --  Declare the slots. The dereferences of a same name share a slot:
         --  the block pinned by the first one cannot be released or replaced
         --  in the region, so the name designates it in the others too (see
         --  Pin_Dereference for the case where it is released implicitly).
         --  Not the dereferences in a loop of the region, which may be
         --  evaluated again for another block: each has its own slot.

         Elmt := First_Elmt (L);
         while Present (Elmt) loop
            declare
               Prev_D : Elmt_Id := First_Elmt (L);
               Prev_S : Elmt_Id := First_Elmt (Slots);
            begin
               while Prev_D /= Elmt loop
                  exit when not In_Loop (Node (Elmt))
                    and then not In_Loop (Node (Prev_D))
                    and then Same_Name
                               (Prefix (Node (Prev_D)), Prefix (Node (Elmt)));
                  Next_Elmt (Prev_D);
                  Next_Elmt (Prev_S);
               end loop;

               if Prev_D /= Elmt then
                  Append_New_Elmt (Node (Prev_S), Slots);
                  Append_New_Elmt (Node (Prev_S), Shared);
                  goto Next_Deref;
               end if;
            end;

            Loc  := Sloc (Node (Elmt));
            Slot := Make_Temporary (Loc, 'G');

            --  The value of a slot must not be tracked by the front end: it
            --  is set in conditional code and read by the cleanup, and a
            --  dereference may be evaluated more than once (in a loop of the
            --  region).

            Set_Address_Taken (Slot);

            Slot_Dcl :=
              Make_Object_Declaration (Loc,
                Defining_Identifier => Slot,
                Object_Definition   =>
                  New_Occurrence_Of
                    (Base_Type (Etype (Prefix (Node (Elmt)))), Loc),
                Expression          => Make_Null (Loc));

            if With_Exc then
               Append_New_Elmt (Slot, Declaration_Slots);
               Append_New_Elmt (Empty, Declaration_Scopes);
               Append_New_Elmt
                 (Insert_Slot_Declaration (Slot_Dcl, List_Containing (N)),
                  Declaration_Guards);

            elsif Outer then
               if No (Declarations (Encl)) then
                  Set_Declarations (Encl, New_List);
               end if;

               Append_New_Elmt (Slot, Declaration_Slots);
               Append_New_Elmt (Encl_Id, Declaration_Scopes);
               Append_New_Elmt
                 (Insert_Slot_Declaration (Slot_Dcl, Declarations (Encl)),
                  Declaration_Guards);

            elsif Is_Empty_List
                    (Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (Before))
            then
               Store_Before_Actions_In_Scope (New_List (Slot_Dcl));

            else
               Insert_Before
                 (First
                    (Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (Before)),
                  Slot_Dcl);
            end if;

            Analyze (Slot_Dcl, Suppress => All_Checks);
            Set_Is_Known_Null (Slot, False);
            Set_Current_Value (Slot, Empty);
            Append_New_Elmt (Slot, Slots);

            <<Next_Deref>>
            Next_Elmt (Elmt);
         end loop;

         --  Rewrite the dereferences and build the statements that remove
         --  the pins (the dereferences of a block are found before those of
         --  the blocks that contain it, so the pins of a block are removed
         --  before those of the blocks that contain it).

         Unpins := New_List;

         declare
            Slot_Elmt : Elmt_Id := First_Elmt (Slots);
            Hoisted   : Elist_Id := No_Elist;
            H_Slots   : Elist_Id := No_Elist;

         begin
            --  The slots whose pins cannot be removed when a function call
            --  returns (see Unpin_After_Call), computed before the
            --  dereferences are rewritten (which puts the outer ones of a
            --  name in the actions of the inner ones)

               Slot_Elmt := First_Elmt (Slots);
               Elmt      := First_Elmt (L);
               while Present (Elmt) loop
                  --  (Nor a dereference of a pointer captured in an object
                  --  before: the block must stay pinned from the capture to
                  --  the last use of the object, see Verify_Pins.)

                  if (Present (Reached_Twice)
                       and then Contains (Reached_Twice, Node (Elmt)))
                    or else In_Loop (Node (Elmt))
                    or else (In_Fact_Action (Node (Elmt))
                              and then not In_Copy_Action (Node (Elmt)))
                    or else No (Elementary_Call_Of (Node (Elmt)))
                    or else Reads_Captured_Pointer (Node (Elmt))
                  then
                     Append_Elmt (Node (Slot_Elmt), Bad_Slots);
                  end if;

                  Next_Elmt (Elmt);
                  Next_Elmt (Slot_Elmt);
               end loop;

            --  The calls of the dereferences that share a slot (computed
            --  before the rewriting too)

            declare
               E1, E2 : Elmt_Id;
               S1, S2 : Elmt_Id;
               C1, C2 : Node_Id;
            begin
               E1 := First_Elmt (L);
               S1 := First_Elmt (Slots);
               while Present (E1) loop
                  E2 := First_Elmt (L);
                  S2 := First_Elmt (Slots);
                  while Present (E2) loop
                     if E1 /= E2
                       and then Node (S1) = Node (S2)
                       and then not Contains (Bad_Slots, Node (S1))
                     then
                        C1 := Elementary_Call_Of (Node (E1));
                        C2 := Elementary_Call_Of (Node (E2));

                        if C1 /= C2 and then Is_Ancestor_Node (C1, C2) then
                           Append_Elmt (Node (S1), Bad_Slots);
                        end if;
                     end if;

                     Next_Elmt (E2);
                     Next_Elmt (S2);
                  end loop;

                  Next_Elmt (E1);
                  Next_Elmt (S1);
               end loop;
            end;

            Elmt := First_Elmt (L);
            Slot_Elmt := First_Elmt (Slots);
            while Present (Elmt) loop
               if not Contains (Bad_Slots, Node (Slot_Elmt)) then
                  Unpin_After_Call (Node (Elmt), Node (Slot_Elmt));
               end if;

               Next_Elmt (Elmt);
               Next_Elmt (Slot_Elmt);
            end loop;

            Slot_Elmt := First_Elmt (Slots);
            Elmt := First_Elmt (L);
            while Present (Elmt) loop
               if Present (Reached_Twice)
                 and then Contains (Reached_Twice, Node (Elmt))
               then
                  if No (Hoisted) then
                     Hoisted := New_Elmt_List;
                     H_Slots := New_Elmt_List;
                  end if;

                  Prepend_Elmt (Node (Elmt), Hoisted);
                  Prepend_Elmt (Node (Slot_Elmt), H_Slots);
               elsif not Pin_At_Capture (Node (Elmt), Node (Slot_Elmt)) then
                  Pin_Dereference
                    (D      => Node (Elmt),
                     Slot   => Node (Slot_Elmt),
                     Repin  => In_Loop (Node (Elmt)),
                     Shared =>
                       Present (Shared)
                         and then Contains (Shared, Node (Slot_Elmt)));
               end if;

               if not Contains (Unpinned, Node (Slot_Elmt)) then
                  Append_List_To (Unpins,
                    Make_Unpin_Statements
                      (Node (Slot_Elmt),
                       Base_Type (Etype (Node (Slot_Elmt)))));
                  Append_New_Elmt (Node (Slot_Elmt), Unpinned);
               end if;

               Next_Elmt (Elmt);
               Next_Elmt (Slot_Elmt);
            end loop;

            --  The dereferences reached more than once are evaluated and
            --  pinned before the construct, the innermost ones first (in
            --  the reverse order of L), and replaced by the pointer they
            --  have evaluated:

            --    Tmp : constant TNIR := Ptr;
            --    if Tmp /= Slot then
            --       [constraint_error when Tmp = null]
            --       <Program_Error if Slot holds another block>
            --       Pin (Tmp.all'Address);
            --       Slot := Tmp;
            --    end if;

            --  so they are evaluated once, and the construct and its copy
            --  read Tmp. This happens for the name of an actual (evaluated
            --  before the call anyway), whose evaluation may then come
            --  before that of the other actuals (an order that Ada allows).

            if Present (Hoisted) then
               declare
                  H_Elmt : Elmt_Id := First_Elmt (Hoisted);
                  S_Elmt : Elmt_Id := First_Elmt (H_Slots);
               begin
                  while Present (H_Elmt) loop
                     Hoist_Pin (Node (H_Elmt), Node (S_Elmt));
                     Next_Elmt (H_Elmt);
                     Next_Elmt (S_Elmt);
                  end loop;
               end;
            end if;

            --  The pins of the dereferences that are only in an actual of a
            --  function call whose result is a copy are removed when the
            --  call returns (see Unpin_After_Call)

            --  A slot shared by several dereferences (of the same name)
            --  qualifies only if each of them qualifies: the slot is then
            --  set again by the next of them after an unpin (see Pin_
            --  Dereference), and no other dereference relies on its pin.

            if Present (Call_Unpins) then
               declare
                  C_Elmt : Elmt_Id := First_Elmt (Call_Unpins);
                  Call   : Node_Id;
                  Done   : constant Elist_Id := New_Elmt_List;
                  Loc    : Source_Ptr;
                  Res    : Entity_Id;
                  Stmts  : List_Id;
                  Typ    : Entity_Id;
                  P_Elmt : Elmt_Id;
               begin
                  while Present (C_Elmt) loop
                     Call := Node (C_Elmt);

                     if Contains (Done, Call) then
                        Next_Elmt (C_Elmt);
                        Next_Elmt (C_Elmt);
                        goto Next_Pair;
                     end if;

                     Append_Elmt (Call, Done);
                     Stmts := New_List;

                     --  The unpins of all the pairs of the call, in order

                     P_Elmt := C_Elmt;
                     while Present (P_Elmt) loop
                        if Node (P_Elmt) = Call then
                           Append_List_To (Stmts,
                             Make_Unpin_Statements
                               (Node (Next_Elmt (P_Elmt)),
                                Base_Type
                                  (Etype (Node (Next_Elmt (P_Elmt))))));
                        end if;

                        Next_Elmt (P_Elmt);
                        Next_Elmt (P_Elmt);
                     end loop;

                     Next_Elmt (C_Elmt);
                     Next_Elmt (C_Elmt);

                     --  A composite result captured by reference in an
                     --  action of the region (Rnn : constant Acc :=
                     --  Call'Reference, see Remove_Side_Effects): the pins
                     --  are removed after that declaration (the result
                     --  object lives until the end of the region, it must
                     --  not become a transient object of an expression)

                     if not Is_Elementary_Type (Etype (Call)) then
                        if Nkind (Parent (Call)) = N_Reference
                          and then Nkind (Parent (Parent (Call))) =
                                     N_Object_Declaration
                          and then Is_List_Member (Parent (Parent (Call)))
                        then
                           Insert_List_After_And_Analyze
                             (Parent (Parent (Call)), Stmts);

                        --  Or copied by an assignment made by the compiler
                        --  (a component of an aggregate built in place,
                        --  A.C := Call), after which the reference passed to
                        --  the call is not used (review 10, fuzz seed
                        --  2002696: P (Node'(L => F (X.L), ...), X.L), the
                        --  pin of the block of X.L taken for F was held
                        --  during P, which releases it)

                        elsif Nkind (Parent (Call)) = N_Assignment_Statement
                          and then Expression (Parent (Call)) = Call
                          and then not Comes_From_Source (Parent (Call))
                          and then Is_List_Member (Parent (Call))
                        then
                           Insert_List_After_And_Analyze
                             (Parent (Call), Stmts);

                        --  Or copied into a new block by an allocator that
                        --  initializes a constant made by the compiler (the
                        --  conversion of the result to an optional type,
                        --  Rnn : constant TNIR := new T'(Call), review 11,
                        --  fuzz seed 6100114: P (X, F (X.K)), F returning
                        --  an array for an optional formal, P releasing X)

                        elsif Nkind (Parent (Call)) = N_Qualified_Expression
                          and then Nkind (Parent (Parent (Call))) =
                                     N_Allocator
                          and then Nkind (Parent (Parent (Parent (Call)))) =
                                     N_Object_Declaration
                          and then Expression (Parent (Parent (Parent (Call))))
                                     = Parent (Parent (Call))
                          and then not Comes_From_Source
                                     (Defining_Identifier
                                        (Parent (Parent (Parent (Call)))))
                          and then Is_List_Member
                                     (Parent (Parent (Parent (Call))))
                        then
                           Insert_List_After_And_Analyze
                             (Parent (Parent (Parent (Call))), Stmts);
                        end if;

                        goto Next_Pair;
                     end if;

                     --  Generate:
                     --    (do
                     --        Res : constant T := Call;
                     --        <unpins>
                     --     in Res)

                     Loc := Sloc (Call);
                     Typ := Etype (Call);
                     Res := Make_Temporary (Loc, 'F');
                     Prepend_To (Stmts,
                       Make_Object_Declaration (Loc,
                         Defining_Identifier => Res,
                         Constant_Present    => True,
                         Object_Definition   => New_Occurrence_Of (Typ, Loc),
                         Expression          => Relocate_Node (Call)));

                     Rewrite (Call,
                       Make_Expression_With_Actions (Loc,
                         Actions    => Stmts,
                         Expression => New_Occurrence_Of (Res, Loc)));
                     Analyze_And_Resolve (Call, Typ, Suppress => All_Checks);

                     <<Next_Pair>>
                  end loop;
               end;
            end if;
         end;

         --  For a declaration, the pins are removed after it (and, if it is
         --  left by an exception, by the cleanup of the enclosing scope, see
         --  above). Otherwise they are removed by the cleanup of the
         --  transient block, before the finalization of its transient
         --  objects. The statements are analyzed with all checks suppressed.

         --  A renaming, or an object of an access type, declared by the
         --  compiler (for example to capture the source of an assignment,
         --  see Capture_Assignment_Source), designates the block for the
         --  rest of its scope: the pins are then removed only by the cleanup
         --  of that scope, when it is left normally or by an exception.

         declare
            Svg : constant Suppress_Record := Scope_Suppress;
         begin
            Scope_Suppress.Suppress := (others => True);

            if Is_Decl
              and then (With_Exc or else Outer)
              and then
                (Nkind (N) = N_Object_Renaming_Declaration
                  or else
                    (Nkind (N) = N_Object_Declaration
                      and then Present (Etype (Defining_Identifier (N)))
                      and then Is_Access_Type
                                 (Etype (Defining_Identifier (N)))))
              and then Flows_Into_Object (L)
              and then not Is_Copied_Declaration
            then
               null;

            elsif Is_Decl then

               --  The initialization of the object may have been expanded
               --  into statements placed right after the declaration (an
               --  aggregate built in place), which contain dereferences of
               --  L: the pins are removed after the last of them, not
               --  before them

               declare
                  Last : Node_Id := Empty;
                  M    : Node_Id;
                  X    : Node_Id;
                  E    : Elmt_Id := First_Elmt (L);
               begin
                  if Is_List_Member (N) then
                     while Present (E) loop
                        X := Node (E);
                        while Present (X)
                          and then not (Is_List_Member (X)
                                         and then List_Containing (X) =
                                                    List_Containing (N))
                        loop
                           X := Parent (X);
                        end loop;

                        if Present (X) and then X /= N then
                           M := Next (N);
                           while Present (M) loop
                              if M = X then
                                 if No (Last) then
                                    Last := X;
                                 else
                                    declare
                                       Y : Node_Id := Next (Last);
                                    begin
                                       while Present (Y) loop
                                          if Y = X then
                                             Last := X;
                                             exit;
                                          end if;

                                          Next (Y);
                                       end loop;
                                    end;
                                 end if;

                                 exit;
                              end if;

                              Next (M);
                           end loop;
                        end if;

                        Next_Elmt (E);
                     end loop;
                  end if;

                  --  (or in the actions to be inserted after it: the
                  --  statements of an aggregate built in place in a
                  --  transient scope, Exp_Aggr.Convert_Aggr_In_Object_Decl,
                  --  which Store_After_Actions_In_Scope would put the
                  --  unpins before, review 10 fuzz seed 1001866)

                  declare
                     Acts : constant List_Id :=
                       Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (After);
                     X     : Node_Id;
                     E     : Elmt_Id := First_Elmt (L);
                  begin
                     if No (Last)
                       and then Present (Acts)
                       and then not Is_Empty_List (Acts)
                     then
                        while Present (E) loop
                           X := Node (E);
                           while Present (X)
                             and then not (Is_List_Member (X)
                                            and then List_Containing (X) =
                                                       Acts)
                           loop
                              X := Parent (X);
                           end loop;

                           if Present (X) then
                              Last := Nlists.Last (Acts);
                              exit;
                           end if;

                           Next_Elmt (E);
                        end loop;
                     end if;
                  end;

                  if Present (Last) then
                     Insert_List_After_And_Analyze (Last, Unpins);
                  else
                     Store_After_Actions_In_Scope (Unpins);
                  end if;
               end;
            else
               --  An assignment whose source has been captured in a
               --  temporary declared by the block that replaces it (see
               --  Capture_Assignment_Source), all the dereferences of the
               --  region being in that declaration: the temporary owns its
               --  value once it has been adjusted, so the pins are removed
               --  at the end of the declarations of the block, before the
               --  target is replaced or finalized (P := P.Left into a plain
               --  record target), and by the cleanup if an exception is
               --  propagated before

               if Nkind (N) = N_Block_Statement
                 and then Nkind (Original_Node (N)) = N_Assignment_Statement
                 and then Present (Declarations (N))
                 and then Present (First (Declarations (N)))
               then
                  declare
                     Capture : Node_Id := First (Declarations (N));
                     All_In  : Boolean := True;
                     E       : Elmt_Id := First_Elmt (L);
                  begin
                     --  (the capture: the declaration that contains the
                     --  first dereference)

                     while Present (Capture)
                       and then not (Nkind (Capture) = N_Object_Declaration
                                      and then Is_Ancestor_Node
                                                 (Capture, Node (E)))
                     loop
                        Next (Capture);
                     end loop;

                     if No (Capture) or else Comes_From_Source (Capture)
                       or else No (Expression (Capture))
                       or else Is_Access_Type
                                 (Etype (Defining_Identifier (Capture)))
                     then
                        All_In := False;
                     end if;

                     while All_In and then Present (E) loop
                        All_In := Is_Ancestor_Node (Capture, Node (E));
                        Next_Elmt (E);
                     end loop;

                     if All_In then
                        Insert_List_After_And_Analyze
                          (Last (Declarations (N)),
                           New_Copy_List_Tree (Unpins));
                     end if;
                  end;

               --  A slot whose dereferences are all in renamings made by the
               --  compiler in the actions before N (the names of components
               --  of an aggregate evaluated before its allocation, see
               --  Hoist_Allocator_Calls), each renaming being used only in
               --  allocators of later actions, which copy the value into a
               --  new block: the references die there, so the pin is removed
               --  after the last of these actions, before N (fuzz seed
               --  3006152: P (R'(Ov => Leaf'(S => X.L.S, ...)), X.L), P
               --  replacing X.L), and by the cleanup if an exception is
               --  propagated before

               else
                  declare
                     Acts : constant List_Id :=
                       Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (Before);
                     After_Acts : constant List_Id :=
                       Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (After);

                     Done     : constant Elist_Id := New_Elmt_List;
                     All_In   : Boolean;
                     Last_Use : Node_Id;
                     Ren      : Entity_Id;
                     M        : Node_Id;
                     Use_OK   : Boolean;
                     In_Other : Boolean;
                     E, E2    : Elmt_Id;
                     S, S2    : Elmt_Id;

                     procedure Check_Deref (D : Node_Id);
                     --  Check that D is in such a renaming, and set Last_Use
                     --  to the last action that uses it if it is later

                     function Check_Use (Nod : Node_Id) return Traverse_Result;
                     --  Check a reference to Ren in an action after the
                     --  renaming: it must be in the value of an allocator
                     --  (read and copied, not the prefix of an attribute or
                     --  captured by reference)

                     function Find_Use (Nod : Node_Id) return Traverse_Result;
                     --  Set In_Other if Nod refers to Ren

                     function Is_Copy_Assignment
                       (Act : Node_Id;
                        D   : Node_Id) return Boolean;
                     --  True if Act is an assignment made by the compiler
                     --  whose expression contains D and is a copy of data
                     --  (of an elementary type other than an access type,
                     --  reading no bound, length or discriminant, without
                     --  call that may execute user code), and whose target
                     --  is a component of an object made by the compiler,
                     --  or the declaration of a constant made by the
                     --  compiler whose value is such a copy

                     procedure Set_Last_Use (M : Node_Id);
                     --  Set Last_Use to M if M comes after it

                     ---------------
                     -- Check_Use --
                     ---------------

                     function Check_Use (Nod : Node_Id)
                       return Traverse_Result
                     is
                        Child : Node_Id;
                        Par   : Node_Id;
                     begin
                        if Is_Entity_Name (Nod) and then Entity (Nod) = Ren
                        then
                           Child := Nod;
                           loop
                              Par := Parent (Child);

                              if No (Par)
                                or else Nkind (Par) in
                                          N_Attribute_Reference
                                        | N_Reference
                                        | N_Object_Renaming_Declaration
                                or else Par = M
                              then
                                 Use_OK := False;
                                 exit;

                              elsif Nkind (Par) = N_Allocator then
                                 exit;
                              end if;

                              Child := Par;
                           end loop;
                        end if;

                        return OK;
                     end Check_Use;

                     procedure Check_Uses is new Traverse_Proc (Check_Use);

                     --------------
                     -- Find_Use --
                     --------------

                     function Find_Use (Nod : Node_Id)
                       return Traverse_Result
                     is
                     begin
                        if Is_Entity_Name (Nod) and then Entity (Nod) = Ren
                        then
                           In_Other := True;
                           return Abandon;
                        end if;

                        return OK;
                     end Find_Use;

                     procedure Find_Uses is new Traverse_Proc (Find_Use);

                     -----------------
                     -- Check_Deref --
                     -----------------

                     procedure Check_Deref (D : Node_Id) is
                        Act : Node_Id := D;
                        X   : Node_Id;
                     begin
                        while Present (Act)
                          and then not (Is_List_Member (Act)
                                         and then List_Containing (Act) = Acts)
                        loop
                           Act := Parent (Act);
                        end loop;

                        --  (or in the copy of an elementary value read from
                        --  the block into a component of an object made by
                        --  the compiler: the aggregate of an actual built in
                        --  a temporary by the actions before N, Tmp.C :=
                        --  X.L.K; the reference dies in that assignment,
                        --  review 12, fuzz seed 7213684: P (X.L, Holder'(Cnt
                        --  => X.L.K, others => <>)), P setting X.L to null)

                        if Present (Act)
                          and then Is_Copy_Assignment (Act, D)
                          and then not In_Loop (D)
                          and then not (Present (Reached_Twice)
                                         and then Contains (Reached_Twice, D))
                          and then not Reads_Captured_Pointer (D)
                        then
                           Set_Last_Use (Act);
                           return;
                        end if;

                        if No (Act)
                          or else Nkind (Act) /= N_Object_Renaming_Declaration
                          or else Comes_From_Source (Act)
                          or else not Is_Ancestor_Node (Name (Act), D)
                          or else In_Loop (D)
                          or else (Present (Reached_Twice)
                                    and then Contains (Reached_Twice, D))
                        then
                           All_In := False;
                           return;
                        end if;

                        Ren := Defining_Identifier (Act);

                        --  Not used in N or in the actions after N

                        In_Other := False;
                        Find_Uses (N);

                        if Present (After_Acts) then
                           X := First (After_Acts);
                           while Present (X) and then not In_Other loop
                              Find_Uses (X);
                              Next (X);
                           end loop;
                        end if;

                        if In_Other then
                           All_In := False;
                           return;
                        end if;

                        --  The actions after the renaming that use it

                        M := Next (Act);
                        while Present (M) loop
                           In_Other := False;
                           Find_Uses (M);

                           if In_Other then
                              Use_OK := True;
                              Check_Uses (M);

                              if not Use_OK then
                                 All_In := False;
                                 return;
                              end if;

                              --  (the last of these actions)

                              Set_Last_Use (M);
                           end if;

                           Next (M);
                        end loop;
                     end Check_Deref;

                     ------------------------
                     -- Is_Copy_Assignment --
                     ------------------------

                     function Is_Copy_Assignment
                       (Act : Node_Id;
                        D   : Node_Id) return Boolean
                     is
                        Found : Boolean := False;
                        Obj   : Node_Id;

                        function Visit (Nod : Node_Id) return Traverse_Result;
                        --  Look for a bound, a length or a discriminant (a
                        --  fact, see In_Copy_Action), or a call that may
                        --  execute user code

                        -----------
                        -- Visit --
                        -----------

                        function Visit (Nod : Node_Id) return Traverse_Result
                        is
                        begin
                           if (Nkind (Nod) = N_Attribute_Reference
                                and then Get_Attribute_Id
                                           (Attribute_Name (Nod)) in
                                             Attribute_First
                                           | Attribute_Last
                                           | Attribute_Length
                                           | Attribute_Range
                                           | Attribute_Range_Length)
                             or else
                               (Nkind (Nod) = N_Selected_Component
                                 and then
                                   Present (Entity (Selector_Name (Nod)))
                                 and then
                                   Ekind (Entity (Selector_Name (Nod))) =
                                     E_Discriminant)
                           then
                              Found := True;
                              return Abandon;
                           end if;

                           return OK;
                        end Visit;

                        procedure Search is new Traverse_Proc (Visit);

                     begin
                        if Nkind (Act) not in N_Assignment_Statement
                                            | N_Object_Declaration
                          or else Comes_From_Source (Act)
                          or else No (Expression (Act))
                          or else not Is_Ancestor_Node (Expression (Act), D)
                          or else No (Etype (Expression (Act)))
                          or else not Is_Elementary_Type
                                        (Etype (Expression (Act)))
                          or else Is_Access_Type (Etype (Expression (Act)))
                          or else Has_User_Code_Call (Act)
                        then
                           return False;
                        end if;

                        --  (or a constant made by the compiler that copies
                        --  such a value, used in an allocator of a later
                        --  action: the components of an aggregate evaluated
                        --  before its allocation, R : constant Integer :=
                        --  X.L.K; P : constant TNIR := new Leaf'(K => R))

                        if Nkind (Act) = N_Object_Declaration then
                           if not Constant_Present (Act)
                             or else Comes_From_Source
                                       (Defining_Identifier (Act))
                           then
                              return False;
                           end if;

                           Search (Expression (Act));
                           return not Found;
                        end if;

                        --  (the target: a component of an object made by the
                        --  compiler, which is not a carrier, see Verify_Pins.
                        --  Declared_Carrier)

                        Obj := Name (Act);

                        if Is_Entity_Name (Obj) then
                           return False;
                        end if;

                        while Nkind (Obj) in N_Selected_Component
                                           | N_Indexed_Component
                        loop
                           Obj := Prefix (Obj);
                        end loop;

                        if not Is_Entity_Name (Obj)
                          or else No (Entity (Obj))
                          or else Comes_From_Source (Entity (Obj))
                          or else Ekind (Entity (Obj)) not in E_Variable
                                                            | E_Constant
                        then
                           return False;
                        end if;

                        Search (Expression (Act));
                        return not Found;
                     end Is_Copy_Assignment;

                     ------------------
                     -- Set_Last_Use --
                     ------------------

                     procedure Set_Last_Use (M : Node_Id) is
                        X : Node_Id;
                     begin
                        if No (Last_Use) then
                           Last_Use := M;
                        else
                           X := Next (Last_Use);
                           while Present (X) and then X /= M loop
                              Next (X);
                           end loop;

                           if Present (X) then
                              Last_Use := M;
                           end if;
                        end if;
                     end Set_Last_Use;

                  begin
                     if Present (Acts) and then not Is_Empty_List (Acts) then
                        E := First_Elmt (L);
                        S := First_Elmt (Slots);
                        while Present (E) loop
                           if not Contains (Done, Node (S)) then
                              Append_Elmt (Node (S), Done);
                              All_In   := True;
                              Last_Use := Empty;

                              E2 := E;
                              S2 := S;
                              while Present (E2) and then All_In loop
                                 if Node (S2) = Node (S) then
                                    Check_Deref (Node (E2));
                                 end if;

                                 Next_Elmt (E2);
                                 Next_Elmt (S2);
                              end loop;

                              if All_In and then Present (Last_Use) then
                                 Insert_List_After_And_Analyze
                                   (Last_Use,
                                    Make_Unpin_Statements
                                      (Node (S),
                                       Base_Type (Etype (Node (S)))));
                              end if;
                           end if;

                           Next_Elmt (E);
                           Next_Elmt (S);
                        end loop;
                     end if;
                  end;
               end if;

               Store_Cleanup_Actions_In_Scope (Unpins);
            end if;

            Scope_Suppress := Svg;
         end;
      end Pin_All;

      ---------------
      -- Note_Call --
      ---------------

      procedure Note_Call (C : Node_Id) is
      begin
         Has_Call   := True;
         User_Calls := User_Calls + 1;
         Append_New_Elmt (C, Call_List);

         if User_Calls = 1 then
            The_Call := C;
         end if;
      end Note_Call;

      ----------
      -- Scan --
      ----------

      procedure Scan (Root : Node_Id) is
      begin
         if Present (Root) then
            Scan_Nodes (Root);
         end if;
      end Scan;

      ---------------
      -- Scan_List --
      ---------------

      procedure Scan_List (L : List_Id) is
         Nod : Node_Id;

      begin
         if Present (L) then
            Nod := First (L);
            while Present (Nod) loop
               Scan (Nod);
               Next (Nod);
            end loop;
         end if;
      end Scan_List;

      -----------
      -- Visit --
      -----------

      function Visit (Nod : Node_Id) return Traverse_Result is
      begin
         case Nkind (Nod) is
            --  (A dereference already pinned for the duration of a loop
            --  that is in the region, see Pin_Iterator_Name, needs no other
            --  pin.)

            when N_Explicit_Dereference =>
               if Body_Depth = 0
                 and then Is_Pinnable_Dereference (Nod)
                 and then Deref_States.Get (Nod).State /= Pinned
                 and then not Has_Pin_Shape (Nod)
               then
                  Append_New_Elmt (Nod, Derefs);

                  --  Reached through a construct that is not its parent: its
                  --  context is not where it is found (see Reached_Twice)

                  if not Reaches_Region (Nod)
                    and then (No (Reached_Twice)
                               or else not Contains (Reached_Twice, Nod))
                  then
                     Append_New_Elmt (Nod, Reached_Twice);
                  end if;

                  --  The region now decides for the dereference

                  if Deref_States.Get (Nod).State = Unregioned then
                     Set_Deref_State (Nod, Unrecorded);
                  end if;
               end if;

            --  A call that may execute user code (see Is_User_Code_Node)

            when N_Allocator
               | N_Entry_Call_Statement
               | N_Function_Call
               | N_Op
               | N_Procedure_Call_Statement
            =>
               if Is_User_Code_Node (Nod) then
                  Note_Call (Nod);
               end if;

            --  Actions held in semantic fields, which are not traversed

            when N_And_Then
               | N_Or_Else
            =>
               Scan_List (Actions (Nod));

            when N_If_Expression =>
               Scan_List (Then_Actions (Nod));
               Scan_List (Else_Actions (Nod));

            when N_Case_Expression_Alternative =>
               Scan_List (Actions (Nod));

            when N_Elsif_Part
               | N_Iteration_Scheme
            =>
               Scan_List (Condition_Actions (Nod));

            --  Nested bodies (generated subprograms)

            when N_Subprogram_Body =>
               Body_Depth := Body_Depth + 1;
               Scan_List (Declarations (Nod));
               Scan (Handled_Statement_Sequence (Nod));
               Body_Depth := Body_Depth - 1;
               return Skip;

            when N_Package_Body
               | N_Package_Declaration
               | N_Protected_Body
               | N_Subprogram_Declaration
               | N_Task_Body
            =>
               return Skip;

            when others =>
               null;
         end case;

         return OK;
      end Visit;

      --  Local variables

      Elmt : Elmt_Id;

   --  Start of processing for Process_Pin_Region

   begin
      if not Pins_Enabled then
         return;
      end if;

      Scan (N);
      Scan_List (Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (Before));
      Scan_List (Scope_Stack.Table (Scop).Actions_To_Be_Wrapped (After));

      if No (Derefs) then
         return;
      end if;

      --  Keep one occurrence of the dereferences reached more than once

      declare
         Next_O : Elmt_Id;
         Other  : Elmt_Id;
      begin
         Elmt := First_Elmt (Derefs);
         while Present (Elmt) loop
            Other := Next_Elmt (Elmt);
            while Present (Other) loop
               Next_O := Next_Elmt (Other);

               if Node (Other) = Node (Elmt) then
                  Remove_Elmt (Derefs, Other);

                  if No (Reached_Twice)
                    or else not Contains (Reached_Twice, Node (Elmt))
                  then
                     Append_New_Elmt (Node (Elmt), Reached_Twice);
                  end if;
               end if;

               Other := Next_O;
            end loop;

            Next_Elmt (Elmt);
         end loop;
      end;

      --  E1: no pins in a region without a call that may execute user code

      if Is_Empty_Elmt_List (Derefs) or else not Has_Call then
         Elmt := First_Elmt (Derefs);
         while Present (Elmt) loop
            Set_Deref_State (Node (Elmt), Elided_E1);
            Next_Elmt (Elmt);
         end loop;

         return;
      end if;

      --  E2: no pin for a dereference whose value is read before the only
      --  call (in an actual passed by copy or in the renaming of an actual
      --  passed by copy for the copy in), nor in a null check (the
      --  pinned dereferences check again), nor for the blocks owned by a
      --  function result or another temporary. The dereferences of the
      --  other checks (indexes, discriminants) and of the elementary
      --  constants of the actions (bounds) establish facts that the other
      --  dereferences may rely upon after a call: they are pinned unless all
      --  the other dereferences are elided.

      declare
         All_Uses_Elided : Boolean := True;
         D               : Node_Id;
         K               : Node_Id;
         L               : Node_Id;
         Next_E          : Elmt_Id;
         Reason          : Deref_State;

      begin
         Elmt := First_Elmt (Derefs);
         while Present (Elmt) loop
            Next_E := Next_Elmt (Elmt);
            D      := Node (Elmt);

            --  (A dereference reached more than once is pinned before the
            --  construct, whatever its context: its parent is only one of
            --  the constructs that contain it.)

            if Present (Reached_Twice) and then Contains (Reached_Twice, D)
            then
               Reason := Unrecorded;
            elsif not In_Loop (D) and then Capture_Value (D) then
               Reason := Elided_E2;
            elsif User_Calls = 1 and then Is_Read_By_Value (D, The_Call) then
               Reason := Elided_E2;
            elsif User_Calls = 1 and then In_Copy_In (D) then
               Reason := Elided_Copy_In;
            elsif In_Null_Check (D) and then Calls_After (D, Empty, Empty) then
               Reason := Elided_Null_Check;
            elsif Is_Fresh_Root (D) then
               Reason := Elided_Fresh;
            elsif In_Sequenced_Operand (D, K, L)
              and then Calls_After (D, K, L)
            then
               Reason := Elided_E5;
            else
               Reason := Unrecorded;
            end if;

            if Reason /= Unrecorded then
               Set_Deref_State (D, Reason);
               Remove_Elmt (Derefs, Elmt);

            elsif not In_Fact_Action (D) then
               All_Uses_Elided := False;
            end if;

            Elmt := Next_E;
         end loop;

         --  The facts too need no pin if no call that may execute user
         --  code comes between the checks they rely upon and them

         --  (all of them or none: a fact whose dereference keeps its pin
         --  may be relied upon by another one, the value of an operand
         --  captured for its validity check after a call, for example)

         if All_Uses_Elided then
            Elmt := First_Elmt (Derefs);
            while Present (Elmt) loop
               D := Node (Elmt);

               if (No (Reached_Twice) or else not Contains (Reached_Twice, D))
                 and then not Calls_After (D, Empty, Empty)
               then
                  All_Uses_Elided := False;
                  exit;
               end if;

               Next_Elmt (Elmt);
            end loop;
         end if;

         if All_Uses_Elided then
            Elmt := First_Elmt (Derefs);
            while Present (Elmt) loop
               Next_E := Next_Elmt (Elmt);
               D      := Node (Elmt);

               if No (Reached_Twice) or else not Contains (Reached_Twice, D)
               then
                  Set_Deref_State (D, Elided_Facts);
                  Remove_Elmt (Derefs, Elmt);
               end if;

               Elmt := Next_E;
            end loop;
         end if;
      end;

      if Is_Empty_Elmt_List (Derefs) then
         return;
      end if;

      Pin_All (Derefs);
   end Process_Pin_Region;

   -----------------------------------
   -- Recheck_Optional_Dereferences --
   -----------------------------------

   procedure Recheck_Optional_Dereferences (N : Node_Id) is
      Derefs : Elist_Id := No_Elist;

      function Collect (Nod : Node_Id) return Traverse_Result;
      --  Record Nod if it is the dereference of an optional object

      -------------
      -- Collect --
      -------------

      function Collect (Nod : Node_Id) return Traverse_Result is
      begin
         if Present (Optional_Deref_Owner (Nod)) then
            Append_New_Elmt (Nod, Derefs);
         end if;

         return OK;
      end Collect;

      procedure Collect_All is new Traverse_Proc (Collect);

      Elmt : Elmt_Id;
      Rev  : Elist_Id := No_Elist;

   --  Start of processing for Recheck_Optional_Dereferences

   begin
      Collect_All (N);

      --  The traversal finds the outer dereferences of a prefix chain last

      if Present (Derefs) then
         Elmt := First_Elmt (Derefs);
         while Present (Elmt) loop
            if No (Rev) then
               Rev := New_Elmt_List (Node (Elmt));
            else
               Prepend_Elmt (Node (Elmt), Rev);
            end if;

            Next_Elmt (Elmt);
         end loop;

         Elmt := First_Elmt (Rev);
         while Present (Elmt) loop
            Apply_Access_Check (Node (Elmt));
            Next_Elmt (Elmt);
         end loop;
      end if;
   end Recheck_Optional_Dereferences;

   ------------------------
   -- Range_Check_Needed --
   ------------------------

   function Range_Check_Needed (Typ : Entity_Id) return Boolean is
      S : constant Entity_Id := Optional_Scalar_Subtype (Typ);
   begin
      return not Range_Checks_Suppressed (S)
        and then not In_Subrange_Of (Optional_Value_Type (Typ), S);
   end Range_Check_Needed;

   -----------------------------------
   -- Replace_Optional_Target_Names --
   -----------------------------------

   function Replace_Optional_Target_Names (N : Node_Id) return Boolean is
      Loc : constant Source_Ptr := Sloc (N);
      Lhs : constant Node_Id    := Name (N);
      Rhs : constant Node_Id    := Expression (N);

      Can_Replace : Boolean := True;
      Lhs_Copy    : Node_Id;

      Indexes      : constant Elist_Id := New_Elmt_List;
      Copy_Indexes : constant Elist_Id := New_Elmt_List;
      --  The index expressions of the target, and those of its analyzed copy

      function Check (Nod : Node_Id) return Traverse_Result;
      --  Clear Can_Replace if Nod declares names (a target name in it could
      --  then denote another object once replaced by a copy of the target)

      procedure Collect (Nam : Node_Id; L : Elist_Id);
      --  Append to L the index expressions of the indexed components of
      --  name Nam, from Nam to its root (not those of the index expressions
      --  themselves)

      function Fixed_Index (E : Node_Id) return Boolean;
      --  True if E, an analyzed index expression, has the same value
      --  whenever it is evaluated in the assignment: a static value, a
      --  constant or an in parameter (not a renaming), a loop parameter

      function Fixed_Name (E : Node_Id) return Boolean;
      --  True if the analyzed name E is an object, or a component of one, or
      --  the designated object of an optional object, possibly indexed by
      --  index expressions that are evaluated again (Fixed_Index is checked
      --  apart): see Is_Reevaluable

      function Replace (Nod : Node_Id) return Traverse_Result;
      --  Replace target name Nod by a copy of the target

      -----------
      -- Check --
      -----------

      function Check (Nod : Node_Id) return Traverse_Result is
      begin
         if Nkind (Nod) in N_Expression_With_Actions
                         | N_Iterated_Component_Association
                         | N_Iterated_Element_Association
                         | N_Quantified_Expression
         then
            Can_Replace := False;
            return Abandon;
         end if;

         return OK;
      end Check;

      procedure Check_Tree is new Traverse_Proc (Check);

      -------------
      -- Collect --
      -------------

      procedure Collect (Nam : Node_Id; L : Elist_Id) is
         P : Node_Id := Nam;
         X : Node_Id;
      begin
         loop
            case Nkind (P) is
               when N_Indexed_Component =>
                  X := First (Expressions (P));
                  while Present (X) loop
                     Append_Elmt (X, L);
                     Next (X);
                  end loop;

                  P := Prefix (P);

               when N_Explicit_Dereference
                  | N_Selected_Component
               =>
                  P := Prefix (P);

               when others =>
                  exit;
            end case;
         end loop;
      end Collect;

      -----------------
      -- Fixed_Index --
      -----------------

      function Fixed_Index (E : Node_Id) return Boolean is
      begin
         if Compile_Time_Known_Value (E) then
            return True;

         elsif Is_Entity_Name (E) and then Present (Entity (E)) then
            return (Ekind (Entity (E)) in E_Constant | E_In_Parameter
                     and then No (Renamed_Object (Entity (E))))
              or else Ekind (Entity (E)) = E_Loop_Parameter;
         end if;

         return False;
      end Fixed_Index;

      ----------------
      -- Fixed_Name --
      ----------------

      function Fixed_Name (E : Node_Id) return Boolean is
      begin
         case Nkind (E) is
            when N_Expanded_Name
               | N_Identifier
            =>
               return Present (Entity (E))
                 and then Is_Object (Entity (E))
                 and then not Treat_As_Volatile (Entity (E));

            when N_Selected_Component =>
               return Present (Etype (E))
                 and then not Treat_As_Volatile (Etype (E))
                 and then Fixed_Name (Prefix (E));

            when N_Indexed_Component =>
               return Fixed_Name (Prefix (E));

            when N_Explicit_Dereference =>
               return Is_Optional_Dereference (E)
                 and then Fixed_Name (Prefix (Prefix (E)));

            when others =>
               return False;
         end case;
      end Fixed_Name;

      -------------
      -- Replace --
      -------------

      function Replace (Nod : Node_Id) return Traverse_Result is
      begin
         if Nkind (Nod) = N_Target_Name then
            Rewrite (Nod, New_Copy_Tree (Lhs));
            return Skip;
         end if;

         return OK;
      end Replace;

      procedure Replace_Tree is new Traverse_Proc (Replace);

      --  Local variables

      Decls : List_Id := No_List;
      E, A  : Elmt_Id;
      Tmp   : Entity_Id;
      Stmt  : Node_Id;

   --  Start of processing for Replace_Optional_Target_Names

   begin
      if not Null_Inclusions_Used
        or else not Expander_Active
        or else not Comes_From_Source (N)
        or else not Has_Target_Names (N)
        or else Analyzed (Lhs)
        or else Analyzed (Rhs)
        or else Nkind (Rhs) = N_Target_Name
      then
         return False;
      end if;

      Check_Tree (Rhs);

      if not Can_Replace then
         return False;
      end if;

      Lhs_Copy := New_Copy_Tree (Lhs);
      Set_Parent (Lhs_Copy, N);
      Preanalyze_Without_Errors (Lhs_Copy);

      --  (only a target of an elementary type, whose target names are read
      --  by copy: a composite target name, renamed by the expansion of the
      --  assignment, keeps its own protocol)

      if Nkind (Lhs_Copy) not in N_Subexpr
        or else Is_Overloaded (Lhs_Copy)
        or else No (Etype (Lhs_Copy))
        or else not Is_Elementary_Type (Etype (Lhs_Copy))
        or else not Has_Optional_Dereference (Lhs_Copy)
        or else not Fixed_Name (Lhs_Copy)
      then
         return False;
      end if;

      --  The index expressions that may change (or have side effects) are
      --  evaluated first, once, into constants (the target name is
      --  evaluated before the source, RM 5.2.1(7/5)), the indexed
      --  components of the target and of its analyzed copy being in the
      --  same order:

      --    declare
      --       I : constant Index := Expr;
      --    begin
      --       X.V (I) := X.V (I) + F (Y);
      --    end;

      Collect (Lhs, Indexes);
      Collect (Lhs_Copy, Copy_Indexes);

      if List_Length (Indexes) /= List_Length (Copy_Indexes) then
         return False;
      end if;

      E := First_Elmt (Indexes);
      A := First_Elmt (Copy_Indexes);
      while Present (E) loop
         if No (Etype (Node (A))) or else Is_Overloaded (Node (A)) then
            return False;

         elsif not Fixed_Index (Node (A)) then
            if No (Decls) then
               Decls := New_List;
            end if;

            Tmp := Make_Temporary (Sloc (Node (E)), 'I');
            Append_To (Decls,
              Make_Object_Declaration (Sloc (Node (E)),
                Defining_Identifier => Tmp,
                Constant_Present    => True,
                Object_Definition   =>
                  New_Occurrence_Of (Base_Type (Etype (Node (A))), Loc),
                Expression          => New_Copy_Tree (Node (E))));
            Rewrite (Node (E), New_Occurrence_Of (Tmp, Sloc (Node (E))));
         end if;

         Next_Elmt (E);
         Next_Elmt (A);
      end loop;

      Replace_Tree (Rhs);
      Set_Has_Target_Names (N, False);

      if Present (Decls) then
         Stmt := Relocate_Node (N);
         Rewrite (N,
           Make_Block_Statement (Loc,
             Declarations               => Decls,
             Handled_Statement_Sequence =>
               Make_Handled_Sequence_Of_Statements (Loc,
                 Statements => New_List (Stmt))));
         Analyze (N);
         return True;
      end if;

      return False;
   end Replace_Optional_Target_Names;

   -----------------------------
   -- Rename_Current_Instance --
   -----------------------------

   procedure Rename_Current_Instance (N : Node_Id; T, V : Entity_Id) is

      function Is_Name_Of
        (Nod  : Node_Id;
         Nam  : Name_Id;
         Scop : Entity_Id) return Boolean
      is
        (if Nkind (Nod) = N_Selected_Component
         then Chars (Selector_Name (Nod)) = Nam
                and then Is_Name_Of (Prefix (Nod), Chars (Scop), Scope (Scop))
         else Nkind (Nod) = N_Identifier and then Chars (Nod) = Nam);
      --  True if Nod is the direct name, or an expanded name, of the entity
      --  Nam declared in Scop. (The scope of T may not be set yet.)

      function Rename (Nod : Node_Id) return Traverse_Result;
      --  Replace Nod if it is a name of T

      ------------
      -- Rename --
      ------------

      function Rename (Nod : Node_Id) return Traverse_Result is
         Par : constant Node_Id := Parent (Nod);

      begin
         if Is_Name_Of (Nod, Chars (T), Scope (V))
           and then not
             (Nkind (Par) in N_Parameter_Association | N_Selected_Component
               and then Selector_Name (Par) = Nod)
         then
            Rewrite (Nod, New_Occurrence_Of (V, Sloc (Nod)));
            Set_Comes_From_Source (Nod);
            return Skip;
         end if;

         return OK;
      end Rename;

      procedure Rename_All is new Traverse_Proc (Rename);

   --  Start of processing for Rename_Current_Instance

   begin
      Rename_All (N);
   end Rename_Current_Instance;

   -------------------------------
   -- Representation_Difference --
   -------------------------------

   function Representation_Difference (W1, W2 : Entity_Id) return String
   is
      function Value_Type (W : Entity_Id) return Entity_Id;
      --  The full view of the type of the values of W

      ----------------
      -- Value_Type --
      ----------------

      function Value_Type (W : Entity_Id) return Entity_Id is
         T : constant Entity_Id := First_Subtype (Optional_Value_Type (W));
         U : constant Entity_Id := Underlying_Type (T);

      begin
         return (if Present (U) then U else T);
      end Value_Type;

      --  Local variables

      T1 : constant Entity_Id := Value_Type (W1);
      T2 : constant Entity_Id := Value_Type (W2);

      function Has_Clause
        (T  : Entity_Id;
         Id : Attribute_Id) return Boolean;
      --  True if attribute Id is specified for T itself

      function Has_Own_Layout return Boolean;
      --  True if a type of the derivations from T2 to T1 has a specified size
      --  or alignment

      function Has_Own_Discriminants return Boolean;
      --  True if one of these types has a discriminant part

      function Parent_Subtype (T : Entity_Id) return Entity_Id;
      --  The first subtype of the parent type of T, or Empty if T is not
      --  derived or is T2

      ----------------
      -- Has_Clause --
      ----------------

      function Has_Clause
        (T  : Entity_Id;
         Id : Attribute_Id) return Boolean
      is
         Clause : constant Node_Id := Get_Attribute_Definition_Clause (T, Id);

      begin
         return Present (Clause)
           and then Is_Entity_Name (Name (Clause))
           and then Present (Entity (Name (Clause)))
           and then First_Subtype (Entity (Name (Clause))) = T;
      end Has_Clause;

      ---------------------------
      -- Has_Own_Discriminants --
      ---------------------------

      function Has_Own_Discriminants return Boolean is
         Decl : Node_Id;
         T    : Entity_Id := T1;

      begin
         while Present (Parent_Subtype (T)) loop
            Decl := Original_Node (Parent (T));

            if Nkind (Decl) in N_Full_Type_Declaration
                             | N_Private_Type_Declaration
              and then Present (Discriminant_Specifications (Decl))
            then
               return True;
            end if;

            T := Parent_Subtype (T);
         end loop;

         return False;
      end Has_Own_Discriminants;

      --------------------
      -- Has_Own_Layout --
      --------------------

      function Has_Own_Layout return Boolean is
         T : Entity_Id := T1;

      begin
         while Present (Parent_Subtype (T)) loop
            if Has_Clause (T, Attribute_Size)
              or else Has_Clause (T, Attribute_Object_Size)
              or else Has_Clause (T, Attribute_Value_Size)
              or else Has_Clause (T, Attribute_Alignment)
            then
               return True;
            end if;

            T := Parent_Subtype (T);
         end loop;

         return False;
      end Has_Own_Layout;

      --------------------
      -- Parent_Subtype --
      --------------------

      function Parent_Subtype (T : Entity_Id) return Entity_Id is
         B : constant Entity_Id := Base_Type (T);

      begin
         if B = Base_Type (T2) or else Etype (B) = B then
            return Empty;
         else
            return First_Subtype (Etype (B));
         end if;
      end Parent_Subtype;

   --  Start of processing for Representation_Difference

   begin
      if Is_Inline_Optional (W1) /= Is_Inline_Optional (W2) then
         return
           "null or & is not represented like null or &, since one of the "
           & "types is private where its null inclusion is declared";

      --  The access type of a boxed wrapper designates a constrained type or
      --  an unconstrained one. A derived type with its own discriminants does
      --  not have the layout of its parent.

      elsif Is_Composite_Type (T1)
        and then Is_Constrained (T1) /= Is_Constrained (T2)
      then
         return "type & is constrained, whereas type & is not";

      elsif Is_Composite_Type (T1) and then Has_Own_Discriminants then
         return "type & does not have the discriminants of type &";

      elsif not Has_Compatible_Representation (T1, T2)
        or else Has_Biased_Representation (T1) /=
                Has_Biased_Representation (T2)
      then
         return "type & does not have the representation of type &";

      --  The sizes and alignments that are known are given by a clause or
      --  computed from the declaration of the types. There may be a clause
      --  for one of the types only.

      elsif (Known_Esize (T1)
              and then Known_Esize (T2)
              and then Esize (T1) /= Esize (T2))
        or else (Known_Alignment (T1)
                  and then Known_Alignment (T2)
                  and then Alignment (T1) /= Alignment (T2))
        or else (Has_Own_Layout
                  and then not (Known_Esize (T2)
                                 and then Known_Alignment (T2)))
      then
         return "type & does not have the size and alignment of type &";

      else
         return "";
      end if;
   end Representation_Difference;

   -------------------------------
   -- Same_Profile_Without_Null --
   -------------------------------

   function Same_Profile_Without_Null (E1, E2 : Entity_Id) return Boolean is
      function Conform (T1, T2 : Entity_Id) return Boolean is
        (T1 = T2
          or else Same_Type_Without_Null (T1, T2)
          or else (if Ekind (T1) = E_Anonymous_Access_Type
                     and then Ekind (T2) = E_Anonymous_Access_Type
                   then Same_Type_Without_Null
                          (Designated_Type (T1), Designated_Type (T2))
                   else Conforming_Types (T1, T2, Type_Conformant)));
      --  T1 and T2 are the types of the results or of formals. The result of
      --  a procedure or entry is Standard_Void_Type.

      F1 : Entity_Id;
      F2 : Entity_Id;

   begin
      if Ekind (E1) = E_Operator then
         return Operator_Matches_Spec (E1, E2, Ignore_Null => True);

      elsif not Conform (Etype (E1), Etype (E2)) then
         return False;
      end if;

      F1 := First_Formal (E1);
      F2 := First_Formal (E2);
      while Present (F1) and then Present (F2) loop
         if not Conform (Etype (F1), Etype (F2)) then
            return False;
         end if;

         Next_Formal (F1);
         Next_Formal (F2);
      end loop;

      return No (F1) and then No (F2);
   end Same_Profile_Without_Null;

   ----------------------------
   -- Same_Type_Without_Null --
   ----------------------------

   function Same_Type_Without_Null (T1, T2 : Entity_Id) return Boolean is
     (Optional_Objects_Used
       and then Base_Type (Type_Without_Null (T1)) =
                Base_Type (Type_Without_Null (T2)));

   -----------------------
   -- Type_Without_Null --
   -----------------------

   function Type_Without_Null (T : Entity_Id) return Entity_Id is
     (if Is_Optional_Type (T) then Optional_Value_Type (T) else T);

   -------------------------------
   -- Rewrite_Call_Without_Null --
   -------------------------------

   procedure Rewrite_Call_Without_Null (N : Node_Id; Nam : Entity_Id) is
      Loc    : constant Source_Ptr := Sloc (N);
      Called : constant Entity_Id  := Called_Subprogram (Nam);
      Assocs : constant List_Id    := New_List;
      Typ    : constant Entity_Id  := Type_Without_Null (Etype (Called));
      Actual : Node_Id;
      F      : Entity_Id;
      New_N  : Node_Id;
      P      : Entity_Id;
      P_Typ  : Entity_Id;

   begin
      F      := First_Formal (Nam);
      P      := First_Formal (Called);
      Actual := First_Actual (N);
      while Present (F) and then Present (Actual) loop
         P_Typ := Type_Without_Null (Etype (P));
         Append_To (Assocs,
           Make_Parameter_Association (Loc,
             Selector_Name             => Make_Identifier (Loc, Chars (P)),
             Explicit_Actual_Parameter =>
               (if Base_Type (P_Typ) = Base_Type (Etype (F))
                then Relocate_Node (Actual)
                else Convert_To (P_Typ, Relocate_Node (Actual)))));

         Next_Actual (Actual);
         Next_Formal (F);
         Next_Formal (P);
      end loop;

      if Nkind (N) = N_Procedure_Call_Statement then
         Rewrite (N,
           Make_Procedure_Call_Statement (Loc,
             Name                   => New_Occurrence_Of (Called, Loc),
             Parameter_Associations => Assocs));
         Analyze (N);
         return;
      end if;

      New_N :=
        Make_Function_Call (Loc,
          Name                   => New_Occurrence_Of (Called, Loc),
          Parameter_Associations => Assocs);

      if Is_Optional_Type (Etype (Called)) then
         New_N :=
           Make_Qualified_Expression (Loc,
             Subtype_Mark => New_Occurrence_Of (Typ, Loc),
             Expression   => New_N);
      end if;

      if Base_Type (Typ) /= Base_Type (Etype (Nam)) then
         New_N := Convert_To (Etype (Nam), New_N);
      end if;

      Rewrite (N, New_N);
      Analyze_And_Resolve (N, Etype (Nam));
   end Rewrite_Call_Without_Null;

   --------------------------------
   -- Qualify_Dependent_Optional --
   --------------------------------

   function Qualify_Dependent_Optional
     (Expr : Node_Id; Typ : Entity_Id) return Node_Id
   is
      Loc      : constant Source_Ptr := Sloc (Expr);
      New_Expr : Node_Id := Relocate_Node (Expr);

   begin
      if Nkind (Unqualify (Expr)) not in N_Case_Expression | N_If_Expression
        and then not Known_In_Optional_Subtype (Expr, Typ)
      then
         New_Expr := Convert_To (Typ, New_Expr);
      end if;

      return
        Make_Qualified_Expression (Loc,
          Subtype_Mark => New_Occurrence_Of (Typ, Loc),
          Expression   => New_Expr);
   end Qualify_Dependent_Optional;

   --------------------------------
   -- Qualify_Intrinsic_Operands --
   --------------------------------

   procedure Qualify_Intrinsic_Operands (N : Node_Id; Nam : Entity_Id) is
      Formal : Entity_Id := First_Formal (Nam);

      procedure Qualify_Operand (Op : Node_Id);
      --  Rewrite operand Op as T'(Op), T being the type of Formal, if it may
      --  be optional, and set Formal to the next formal parameter

      ---------------------
      -- Qualify_Operand --
      ---------------------

      procedure Qualify_Operand (Op : Node_Id) is
         Loc : constant Source_Ptr := Sloc (Op);
      begin
         if not Has_Optional_Interp (Op) then
            null;

         --  In a template, the operator must keep its entity, which would be
         --  lost with a qualified operand (see Save_References_In_Operator in
         --  Sem_Ch12). The operand is resolved, but resolved again with N.

         elsif Inside_A_Generic then
            Resolve (Op, Base_Type (Etype (Formal)));
            Set_Analyzed (Op, False);

         else
            Rewrite (Op,
              Make_Qualified_Expression (Loc,
                Subtype_Mark =>
                  New_Occurrence_Of (Base_Type (Etype (Formal)), Loc),
                Expression   => Relocate_Node (Op)));
            Analyze (Op);
         end if;

         Next_Formal (Formal);
      end Qualify_Operand;

   --  Start of processing for Qualify_Intrinsic_Operands

   begin
      if Nkind (N) in N_Binary_Op then
         Qualify_Operand (Left_Opnd (N));
      end if;

      Qualify_Operand (Right_Opnd (N));
   end Qualify_Intrinsic_Operands;

   ---------------------------------
   -- Resolve_Optional_Conversion --
   ---------------------------------

   procedure Resolve_Optional_Conversion (N : Node_Id; Typ : Entity_Id) is
      Loc  : constant Source_Ptr := Sloc (N);
      Expr : Node_Id;

      Source_Sub : Entity_Id := Empty;
      Source_Typ : Entity_Id;
      --  The optional type that N is converted from, if Typ is not optional,
      --  and its subtype

   begin
      --  The dependent expressions of a conditional expression are converted
      --  individually (they may be null, values of the designated type and
      --  optional objects): the conditional expression is resolved with the
      --  expected type, which is applied to each of them. Likewise for the
      --  bounds of a range. This does not apply to the result of the expansion
      --  of an expression that was resolved during its analysis.

      if Nkind (N) in N_Case_Expression | N_If_Expression | N_Range
        and then not Analyzed (N)
      then
         --  A condition or the selector of a case gives only a class of types

         if Typ in Any_Boolean | Any_Discrete then
            Source_Typ :=
              (if Is_Overloaded (N)
               then Optional_Interp (Typ, N)
               else Etype (N));
            Source_Sub := Base_Type (Optional_Value_Type (Source_Typ));
         else
            Source_Sub := Typ;
         end if;

         Set_Is_Overloaded (N, False);
         Set_Etype (N, Source_Sub);
         Resolve (N, Source_Sub);
         return;
      end if;

      --  The type of a delta aggregate is that of its base expression, which
      --  is a wrapper (X with delta ...) when the aggregate is expected to be
      --  of the wrapper type: it is an aggregate of the designated type,
      --  whose base is the designated value.

      if Nkind (N) = N_Delta_Aggregate
        and then Is_Optional_Wrapper (Etype (Expression (N)))
      then
         Undo_Inline_Check (Expression (N));
         Rewrite (Expression (N),
           Make_Designated_Ref (Relocate_Node (Expression (N))));
         Analyze (Expression (N));
         Set_Etype (N, Etype (Expression (N)));
      end if;

      --  The value of type T in a predicate of T, passed for a parameter null
      --  or T: its predicate would be checked again, by a call of the same
      --  function. This is a warning for a parameter of type T, but an error
      --  here, as the support subprograms of the wrapper do not exist yet.

      if Is_Optional_Type (Typ)
        and then Has_Predicates (Optional_Value_Subtype (Typ))
        and then In_Predicate_Function (N, Optional_Value_Subtype (Typ))
      then
         if Is_Entity_Name (N)
           and then Present (Entity (N))
           and then Is_Formal (Entity (N))
         then
            Error_Msg_NE
              ("current instance of type & cannot be converted to an optional "
               & "object", N, Optional_Value_Subtype (Typ));
         else
            Error_Msg_NE
              ("value of type & cannot be converted to an optional object in "
               & "its own predicate", N, Optional_Value_Subtype (Typ));
         end if;

         Error_Msg_NE
           ("\\use an explicit subtype of & to carry the predicate",
            N, Optional_Value_Subtype (Typ));
         Rewrite (N, Make_Null (Loc));
         Analyze_And_Resolve (N, Typ);
         return;
      end if;

      if Is_Optional_Type (Typ) then
         Expr := Relocate_Node (N);

      elsif not Is_Overloaded (N) then
         Source_Sub := Etype (N);
         Source_Typ := Base_Type (Source_Sub);
         Expr       := Relocate_Node (N);

      --  The interpretation of N is chosen by a qualified expression

      else
         Source_Typ := Optional_Interp (Typ, N);
         Source_Sub := Source_Typ;
         Expr       :=
           Make_Qualified_Expression (Loc,
             Subtype_Mark => New_Occurrence_Of (Source_Typ, Loc),
             Expression   => Relocate_Node (N));
      end if;

      --  Generate:
      --    (_h => True, _v => T'(N))

      if Is_Inline_Optional (Typ) then

         --  The default expression of a component: the predicate of S is only
         --  checked for expressions from source (Predicate_Check_In_Scope).

         if Inside_Init_Proc
           and then Present (Optional_Scalar_Subtype (Typ))
         then
            Set_Comes_From_Source (Expr, True);
         end if;

         Rewrite (N,
           Make_Aggregate (Loc,
             Component_Associations => New_List (
               Make_Component_Association (Loc,
                 Choices    => New_List (
                   Make_Identifier (Loc, Name_Find ("_h"))),
                 Expression => New_Occurrence_Of (Standard_True, Loc)),
               Make_Component_Association (Loc,
                 Choices    => New_List (
                   Make_Identifier (Loc, Name_Find ("_v"))),
                 Expression =>
                   Make_Qualified_Expression (Loc,
                     Subtype_Mark =>
                       New_Occurrence_Of (Optional_Value_Subtype (Typ), Loc),
                     Expression   => Expr)))));

      --  Generate:
      --    (_p => new T'(N))

      elsif Is_Optional_Wrapper (Typ) then
         --  The bounds of an array become those of S:
         --    (_p => new S'(S (T'(N))))
         --  except for the operand of a qualified expression, and an aggregate
         --  with an others choice, which has the bounds of S.

         if Is_Array_Type (Optional_Value_Subtype (Typ))
           and then Present (Optional_Scalar_Subtype (Typ))
           and then Is_Constrained (Optional_Value_Subtype (Typ))
           and then not (Nkind (Parent (N)) = N_Qualified_Expression
                          and then Comes_From_Source (Parent (N)))
           and then not Has_Others_Choice
                          (N, Number_Dimensions (Optional_Value_Subtype (Typ)))
         then
            Expr :=
              Make_Type_Conversion (Loc,
                Subtype_Mark =>
                  New_Occurrence_Of (Optional_Value_Subtype (Typ), Loc),
                Expression   =>
                  Make_Qualified_Expression (Loc,
                    Subtype_Mark =>
                      New_Occurrence_Of (Optional_Designated_Type (Typ), Loc),
                    Expression   => Expr));
         end if;

         Rewrite (N,
           Make_Boxed_Aggregate (Optional_Value_Subtype (Typ), Expr));

      --  The current instance of an optional subtype in an aspect of it, in a
      --  template: its component would be taken as an expanded name. The
      --  instances convert the parameter of the predicate function.

      elsif Inside_A_Generic
        and then Is_Entity_Name (N)
        and then Is_Type (Entity (N))
      then
         Set_Etype (N, Typ);
         return;

      --  Generate:
      --    N._v

      elsif Is_Inline_Optional (Source_Typ) then
         Check_Out_Formal_Value
           (N, Expr, Optional_Value_Subtype (Source_Sub));
         Rewrite (N, Make_Inline_Value (Expr));
         Analyze (N);

         --  The value of null or S is of subtype S, whereas component _v is
         --  of the first subtype. This is not known for a formal of mode out.

         if Present (Optional_Scalar_Subtype (Source_Sub))
           and then (Is_Actual_Out_Or_In_Out_Parameter (N)
                      or else not Is_Part_Of_Out_Formal (Expr))
         then
            Set_Etype (N, Optional_Scalar_Subtype (Source_Sub));
         end if;

         Resolve (N, Typ);
         return;

      --  Generate:
      --    N._p.all

      else
         Rewrite (N, Make_Designated_Ref (Expr));
         Undo_Inline_Check (Prefix (Prefix (N)));
      end if;

      Analyze_And_Resolve (N, Typ);
   end Resolve_Optional_Conversion;

   -------------------------------
   -- Check_Static_Null_Operand --
   -------------------------------

   procedure Check_Static_Null_Operand (N : Node_Id) is
      function Is_Static_Null (Op : Node_Id) return Boolean;
      --  True if Op is the converted value of a static constant that is null.
      --  Null is static for numeric subtypes only (RM 4.9).

      function May_Be_Unevaluated return Boolean;
      --  True if N is in a part of an expression that is evaluated only under
      --  some condition, which may exclude null. The condition is not static
      --  (Max /= null, with a constant Max), so this includes more than the
      --  parts that are statically unevaluated (RM 4.9(32.1/3)).

      --------------------
      -- Is_Static_Null --
      --------------------

      function Is_Static_Null (Op : Node_Id) return Boolean is
         Val : Node_Id;

      begin
         if not Is_Inline_Value (Op)
           or else not Is_Entity_Name (Prefix (Op))
           or else Ekind (Entity (Prefix (Op))) /= E_Constant
           or else not Is_Numeric_Type (Etype (Op))
           or else not Is_Static_Subtype
                         (Optional_Value_Subtype (Etype (Prefix (Op))))
         then
            return False;
         end if;

         Val := Constant_Value (Entity (Prefix (Op)));

         --  (_h => False), possibly with an association for _v

         return Present (Val)
           and then Nkind (Val) = N_Aggregate
           and then Is_Entity_Name
                      (Expression (First (Component_Associations (Val))))
           and then Entity
                      (Expression (First (Component_Associations (Val)))) =
                                                               Standard_False;
      end Is_Static_Null;

      ------------------------
      -- May_Be_Unevaluated --
      ------------------------

      function May_Be_Unevaluated return Boolean is
         Child : Node_Id := N;
         Par   : Node_Id := Parent (N);

      begin
         while Present (Par) loop
            case Nkind (Par) is
               when N_Short_Circuit =>
                  if Child = Right_Opnd (Par) then
                     return True;
                  end if;

               when N_If_Expression =>
                  if Child /= First (Expressions (Par)) then
                     return True;
                  end if;

               --  A declare expression, or the expansion of a quantified one,
               --  but not the left operand of a short circuit, which Resolve_
               --  Short_Circuit wraps in such a node.

               when N_Expression_With_Actions =>
                  if Nkind (Original_Node (Par)) in
                       N_Expression_With_Actions | N_Quantified_Expression
                  then
                     return True;
                  end if;

               when N_Case_Expression_Alternative
                  | N_Iterated_Component_Association
                  | N_Iterated_Element_Association
                  | N_Quantified_Expression
               =>
                  return True;

               when others =>
                  --  Not the end of the search for the statements that result
                  --  from the expansion of an expression, such as the loop
                  --  that replaces a quantified expression, nor for the
                  --  declarations of a declare expression.

                  exit when Comes_From_Source (Par)
                    and then (Is_Statement (Par) or else Is_Declaration (Par))
                    and then Nkind (Parent (Par)) /= N_Expression_With_Actions;
            end case;

            Child := Par;
            Par   := Parent (Par);
         end loop;

         return False;
      end May_Be_Unevaluated;

      --  Local variables

      R : constant Node_Id := Right_Opnd (N);
      L : constant Node_Id :=
        (if Nkind (N) in N_Binary_Op then Left_Opnd (N) else R);

   --  Start of processing for Check_Static_Null_Operand

   begin
      if (Is_Static_Null (L)
           and then (Is_Static_Null (R) or else Is_OK_Static_Expression (R)))
        or else (Is_Static_Null (R) and then Is_OK_Static_Expression (L))
      then
         if not (In_Instance or else May_Be_Unevaluated) then
            Error_Msg_N
              ("static expression with null operand raises Constraint_Error",
               N);
         end if;
      end if;
   end Check_Static_Null_Operand;

   ---------------------------------
   -- Resolve_Optional_Membership --
   ---------------------------------

   function Resolve_Optional_Membership (N : Node_Id) return Boolean is
      L : constant Node_Id := Left_Opnd (N);
      R : constant Node_Id := Right_Opnd (N);

      Alt : Node_Id;
      Typ : Entity_Id := Empty;
      --  The type of the test, without null

      function Check_Node (E : Node_Id) return Traverse_Result is
        (if Nkind (E) in N_Subexpr
           and then Has_Optional_Interp (E, Inline_Only => True)
         then Abandon
         else OK);

      function Check_Tree is new Traverse_Func (Check_Node);
      --  Return Abandon if there is a scalar optional in a tree

      function Is_Mark (E : Node_Id) return Boolean is
        (Is_Entity_Name (E)
          and then Present (Entity (E))
          and then Is_Type (Entity (E)));

      function Is_Match (T : Entity_Id) return Boolean is
        (Covers (Typ, Operand_Type_Without_Null (T))
          or else Covers (Operand_Type_Without_Null (T), Typ));
      --  True if T is the type of the test, apart from a null inclusion

      procedure Resolve_Choice (C : Node_Id);
      --  Resolve choice C

      procedure Resolve_Operand (E : Node_Id);
      --  Resolve E, the left operand or a value, with its own type if it is
      --  optional.

      procedure Set_Test_Type (E : Node_Id);
      --  Set Typ, if not done yet, according to operand E. The type of L has
      --  been set by the analysis if it is overloaded.

      procedure Wrap_Checks (E : Node_Id);
      --  E is a value or a bound of a choice. In a list, the null checks of
      --  its operands must come after the evaluation of L, and only if no
      --  previous choice holds: provide a place for them, as for the operand
      --  of a short circuit.

      --------------------
      -- Resolve_Choice --
      --------------------

      procedure Resolve_Choice (C : Node_Id) is
      begin
         if Nkind (C) = N_Null and then Is_Inline_Optional (Etype (L)) then
            Set_Etype (C, Base_Type (Etype (L)));

         elsif Nkind (C) = N_Range then
            Wrap_Checks (Low_Bound (C));
            Wrap_Checks (High_Bound (C));
            Resolve (C, Typ);

         elsif not Is_Mark (C) then
            Resolve_Operand (C);

         elsif Is_Match (Etype (C)) then
            Freeze_Expression (C);

         else
            Error_Msg_N ("incompatible types", N);
         end if;
      end Resolve_Choice;

      ---------------------
      -- Resolve_Operand --
      ---------------------

      procedure Resolve_Operand (E : Node_Id) is
         Found : Entity_Id := Empty;
         I     : Interp_Index;
         It    : Interp;

      begin
         if not Is_Overloaded (E) then
            if Is_Match (Etype (E)) then
               Found := Etype (E);
            end if;

         else
            Get_First_Interp (E, I, It);
            while Present (It.Typ) loop
               if Is_Match (It.Typ) then
                  if Present (Found)
                    and then Base_Type (Found) /= Base_Type (It.Typ)
                  then
                     Ambiguous_Operands (N);
                     return;
                  end if;

                  Found := It.Typ;
               end if;

               Get_Next_Interp (I, It);
            end loop;
         end if;

         if No (Found) then
            Error_Msg_N ("incompatible types", N);
            return;
         end if;

         --  An interpretation of the left operand gives the type of a test
         --  against literals.

         if E = L and then not Is_Universal_Numeric_Type (Found) then
            Typ := Base_Type (Operand_Type_Without_Null (Found));
         end if;

         --  This must come after the choice of the interpretation, since it
         --  leaves only one type to E if it is overloaded.

         if E /= L then
            Wrap_Checks (E);
         end if;

         --  A universal value is not converted to the type of a subtype mark:
         --  it may be out of its range (see Resolve_Membership_Op).

         if Is_Inline_Optional (Found)
           or else (Is_Universal_Numeric_Type (Found) and then Present (R))
         then
            Resolve (E, Base_Type (Found));
         else
            Resolve (E, Typ);
         end if;

         Check_Unset_Reference (E);
      end Resolve_Operand;

      -------------------
      -- Set_Test_Type --
      -------------------

      procedure Set_Test_Type (E : Node_Id) is
         T : constant Entity_Id := Operand_Type_Without_Null (Etype (E));

      begin
         if Nkind (E) /= N_Null
           and then (E = L or else not Is_Overloaded (E))
           and then (No (Typ) or else Is_Universal_Numeric_Type (Typ))
         then
            Typ := Base_Type (T);
         end if;
      end Set_Test_Type;

      -----------------
      -- Wrap_Checks --
      -----------------

      procedure Wrap_Checks (E : Node_Id) is
         Expr : Node_Id;

      begin
         if Expander_Active
           and then No (R)
           and then Nkind (E) /= N_Expression_With_Actions
           and then Check_Tree (E) = Abandon
         then
            Expr := Relocate_Node (E);
            Save_Interps (E, Expr);
            Rewrite (E,
              Make_Expression_With_Actions (Sloc (E),
                Actions    => New_List,
                Expression => Expr));
            Analyze (E);
         end if;
      end Wrap_Checks;

   --  Start of processing for Resolve_Optional_Membership

   begin
      if Etype (L) = Any_Type then
         return False;

      elsif Present (R) then
         if Etype (R) = Any_Type
           or else not (Has_Optional_Interp (L, Inline_Only => True)
                         or else (Is_Mark (R)
                                   and then Is_Inline_Optional (Etype (R))))
         then
            return False;
         end if;

         --  The interpretation of L has been chosen for a range

         if Is_Mark (R) then
            Set_Test_Type (R);
         else
            Set_Test_Type (L);
            Set_Test_Type (R);
         end if;

         Resolve_Operand (L);
         Resolve_Choice (R);
         return True;
      end if;

      if not Has_Optional_Interp (L, Inline_Only => True) then
         Alt := First (Alternatives (N));
         while Present (Alt) and then Check_Tree (Alt) /= Abandon loop
            Next (Alt);
         end loop;

         if No (Alt) then
            return False;
         end if;
      end if;

      Set_Test_Type (L);
      Alt := First (Alternatives (N));
      while Present (Alt) loop
         if Etype (Alt) = Any_Type then
            return False;
         end if;

         Set_Test_Type (Alt);
         Next (Alt);
      end loop;

      Resolve_Operand (L);

      Alt := First (Alternatives (N));
      while Present (Alt) loop
         Resolve_Choice (Alt);
         Next (Alt);
      end loop;

      return True;
   end Resolve_Optional_Membership;

   -------------------------------
   -- Resolve_Optional_Operands --
   -------------------------------

   procedure Resolve_Optional_Operands (N : Node_Id) is
      procedure Convert_Operand (Op : Node_Id);
      --  Replace operand Op by its value if it is a scalar optional

      ---------------------
      -- Convert_Operand --
      ---------------------

      procedure Convert_Operand (Op : Node_Id) is
      begin
         if not Is_Overloaded (Op) then
            if Is_Inline_Optional (Etype (Op)) then
               Resolve_Optional_Conversion
                 (Op, Base_Type (Optional_Value_Type (Etype (Op))));
            end if;

         --  The operators of fixed-point types do not give the type of their
         --  operands, whose interpretations are examined by the resolution.

         elsif Nkind (N) in N_Op_Divide | N_Op_Multiply
           and then Present (Etype (N))
           and then (Is_Fixed_Point_Type (Etype (N))
                      or else Etype (N) in Any_Fixed | Universal_Fixed)
           and then Has_Optional_Interp (Op, Inline_Only => True)
         then
            Error_Msg_N
              ("ambiguous optional operand of fixed-point operator must be "
               & "qualified", Op);
            Set_Etype (N, Any_Type);
         end if;
      end Convert_Operand;

   --  Start of processing for Resolve_Optional_Operands

   begin
      if Nkind (N) in N_Binary_Op then
         Convert_Operand (Left_Opnd (N));
      end if;

      Convert_Operand (Right_Opnd (N));
   end Resolve_Optional_Operands;

   ---------------------------
   -- Resolve_Optional_Null --
   ---------------------------

   procedure Resolve_Optional_Null (N : Node_Id; Typ : Entity_Id) is
      Loc : constant Source_Ptr := Sloc (N);
      Par : constant Node_Id    := Parent (N);

   begin
      --  The null literal is left as is in the contexts where it is
      --  expanded specifically.

      --  A user-defined equality (only in instances, see Check_Optional_
      --  Equality) is called with an aggregate.

      if (Nkind (Par) in N_Op_Eq | N_Op_Ne
           and then (No (Entity (Par))
                      or else Ekind (Entity (Par)) = E_Operator))
        or else (Nkind (Par) = N_Assignment_Statement
                  and then Expression (Par) = N)
      then
         Set_Etype (N, Typ);

      --  Generate:
      --    (_h => False, _v => <>)

      elsif Is_Inline_Optional (Typ) then
         Rewrite (N,
           Make_Aggregate (Loc,
             Component_Associations => New_List (
               Make_Component_Association (Loc,
                 Choices    => New_List (
                   Make_Identifier (Loc, Name_Find ("_h"))),
                 Expression => New_Occurrence_Of (Standard_False, Loc)),
               Make_Component_Association (Loc,
                 Choices     => New_List (
                   Make_Identifier (Loc, Name_Find ("_v"))),
                 Expression  => Empty,
                 Box_Present => True))));

         Analyze_And_Resolve (N, Typ);

      --  Generate:
      --    (_p => null)

      else
         Rewrite (N,
           Make_Aggregate (Loc,
             Component_Associations => New_List (
               Make_Component_Association (Loc,
                 Choices    => New_List (
                   Make_Identifier (Loc, Wrapper_Component_Name)),
                 Expression => Make_Null (Loc)))));

         Analyze_And_Resolve (N, Typ);
      end if;
   end Resolve_Optional_Null;

   -----------------------------
   -- Rewrite_Optional_Prefix --
   -----------------------------

   procedure Rewrite_Optional_Prefix (P : Node_Id) is
   begin
      --  The current instance of an optional subtype in its predicate, which
      --  is analyzed there for a template or for the pragma: a dereference
      --  would be saved, with a type name as its prefix. The expression is
      --  analyzed again with the parameter of the predicate function.

      if Is_Entity_Name (P)
        and then Is_Type (Entity (P))
        and then Is_Current_Instance (P)
      then
         Set_Etype (P, Optional_Designated_Type (Etype (P)));
         return;
      end if;

      Undo_Inline_Check (P);
      Rewrite (P, Make_Designated_Ref (Relocate_Node (P)));
      Analyze (P);
      Establish_Pin_Region (P);
   end Rewrite_Optional_Prefix;

   ----------------------------
   -- Resolve_Mixed_Equality --
   ----------------------------

   function Resolve_Mixed_Equality
     (N   : Node_Id;
      Typ : Entity_Id) return Boolean
   is
      Opt : Node_Id;
      Val : Node_Id;

   begin
      if not Is_Mixed_Optional_Equality (N) then
         return False;
      end if;

      Mixed_Operands (N, Opt, Val);
      Resolve (Opt, Etype (Opt));

      --  The operands of the predefined equality are of the base type of a
      --  scalar type: a value outside of T is different from all those of T,
      --  it does not fail a check.

      if Is_Inline_Optional (Base_Type (Etype (Opt))) then
         Resolve (Val, Base_Type (Optional_Value_Type (Etype (Opt))));
      else
         Resolve (Val, Optional_Value_Type (Etype (Opt)));
      end if;

      Set_Etype (N, Base_Type (Typ));

      --  The operator is left in the tree and expanded later (see Expand_
      --  Mixed_Equality), also after a preanalysis: replacing it without
      --  the removal of the side effects of the operands, which needs the
      --  expander, would evaluate them twice in the copies of the tree.

      return True;
   end Resolve_Mixed_Equality;

   -----------------------------
   -- Retry_Optional_Operator --
   -----------------------------

   function Retry_Optional_Operator (N : Node_Id) return Boolean is
      L : constant Node_Id :=
        (if Nkind (N) in N_Binary_Op then Left_Opnd (N) else Empty);
      R : constant Node_Id :=
        (if Nkind (N) in N_Op then Right_Opnd (N) else Empty);

      function Has_Value_Of (Op : Node_Id; T : Entity_Id) return Boolean;
      --  True if Op is not the null literal and has an interpretation whose
      --  type is covered by T, and the predefined operators of T are visible
      --  at N

      function Is_Optional_Operand (Op : Node_Id) return Boolean;
      --  True if Op is an operand of an optional wrapper type, without other
      --  interpretation

      procedure Qualify_Operand (Op : Node_Id);
      --  Rewrite Op, an operand of an optional wrapper type, as T'(Op), T
      --  being the type of its value, and analyze it, but do not resolve it

      ------------------
      -- Has_Value_Of --
      ------------------

      function Has_Value_Of (Op : Node_Id; T : Entity_Id) return Boolean is
         I  : Interp_Index;
         It : Interp;

      begin
         --  The equality of T must be visible, as for two values of T

         if Nkind (Op) = N_Null
           or else not Is_Visible_Operator (N, Base_Type (T))
         then
            return False;

         elsif not Is_Overloaded (Op) then
            return Covers (T, Etype (Op));
         end if;

         Get_First_Interp (Op, I, It);
         while Present (It.Typ) loop
            if Covers (T, It.Typ) then
               return True;
            end if;

            Get_Next_Interp (I, It);
         end loop;

         return False;
      end Has_Value_Of;

      -------------------------
      -- Is_Optional_Operand --
      -------------------------

      function Is_Optional_Operand (Op : Node_Id) return Boolean is
      begin
         return Present (Op)
           and then not Is_Overloaded (Op)
           and then Present (Etype (Op))
           and then Is_Optional_Type (Etype (Op));
      end Is_Optional_Operand;

      ---------------------
      -- Qualify_Operand --
      ---------------------

      procedure Qualify_Operand (Op : Node_Id) is
         Loc : constant Source_Ptr := Sloc (Op);
         Typ : constant Entity_Id  := Optional_Value_Type (Etype (Op));
      begin
         Rewrite (Op,
           Make_Qualified_Expression (Loc,
             Subtype_Mark => New_Occurrence_Of (Typ, Loc),
             Expression   => Relocate_Node (Op)));
         Analyze (Op);
      end Qualify_Operand;

   --  Start of processing for Retry_Optional_Operator

   begin
      if No (R)
        or else R = Error
        or else Etype (R) = Any_Type
        or else (Present (L) and then (L = Error or else Etype (L) = Any_Type))
      then
         return False;

      --  No predefined operator of the values of the scalar optionals applies.
      --  They are replaced by their values for the error messages: Operator_
      --  Check reports some of the mismatches by resolving an operand with the
      --  type of the other one. The values are not resolved here: there would
      --  be no error in Operator_Check for an operand that is resolved.

      elsif Nkind (N) not in N_Op_Eq | N_Op_Ne
        and then (Has_Optional_Interp (L, Inline_Only => True)
                   or else Has_Optional_Interp (R, Inline_Only => True))
      then
         if Nkind (N) = N_Op_Concat then
            Error_Msg_N
              ("operator& is not yet supported for optional scalar objects",
               N);
            return True;

         elsif (Present (L) and then Is_Overloaded (L))
           or else Is_Overloaded (R)
         then
            Error_Msg_N ("invalid operand types for operator&", N);
            return True;
         end if;

         if Is_Optional_Operand (L) then
            Qualify_Operand (L);
         end if;

         if Is_Optional_Operand (R) then
            Qualify_Operand (R);
         end if;

         return False;

      elsif not (Is_Optional_Operand (L) or else Is_Optional_Operand (R)) then
         return False;

      --  An equality between an optional object and a value of its
      --  designated type: False (True for "/=") if the object is null,
      --  otherwise the equality of the values (AI22-0152-1: the optional
      --  subtype includes the values of the designated type). Not a
      --  dereference, which would raise Constraint_Error when the object is
      --  null. The operator is replaced when it is resolved or expanded
      --  (see Resolve_Mixed_Equality and Expand_Mixed_Equality).

      elsif Nkind (N) in N_Op_Eq | N_Op_Ne then
         if (Is_Optional_Operand (L)
              and then not Is_Optional_Operand (R)
              and then Has_Value_Of (R, Optional_Value_Type (Etype (L))))
           or else
             (Is_Optional_Operand (R)
               and then not Is_Optional_Operand (L)
               and then
                 Has_Value_Of (L, Optional_Value_Type (Etype (R))))
         then
            --  The predefined operator of Standard, so that the operator
            --  has an interpretation for its resolution

            declare
               Op : Entity_Id := Get_Name_Entity_Id (Chars (N));
            begin
               while Present (Op) and then Ekind (Op) /= E_Operator loop
                  Op := Homonym (Op);
               end loop;

               if No (Op) then
                  return False;
               end if;

               Set_Entity (N, Op);
            end;

            Set_Etype (N, Standard_Boolean);
            Set_Is_Mixed_Optional_Equality (N);
            return True;
         end if;

         return False;

      --  Another predefined operator whose operand is an optional object
      --  ("&", relational operators, logical operators on arrays): its
      --  value, as if it were qualified by its designated type T'(X) (the
      --  dereference with an access check, see Resolve_Optional_Conversion;
      --  the qualified expression is captured as a whole by the expansion
      --  of the operator when it uses the operand twice), and N is analyzed
      --  again.

      else
         if Is_Optional_Operand (L) then
            Qualify_Operand (L);
         end if;

         if Is_Optional_Operand (R) then
            Qualify_Operand (R);
         end if;

         Set_Etype (N, Empty);
         Set_Entity (N, Empty);
         Analyze (N);
         return True;
      end if;
   end Retry_Optional_Operator;

   ----------------------
   -- Result_May_Refer --
   ----------------------

   function Result_May_Refer (Call : Node_Id) return Boolean is
      Visited : Elist_Id := No_Elist;

      function Has_Reference (T : Entity_Id) return Boolean;
      --  True if a value of type T may hold an access value

      -------------------
      -- Has_Reference --
      -------------------

      function Has_Reference (T : Entity_Id) return Boolean is
         Comp : Entity_Id;
         U    : Entity_Id;

      begin
         if No (T) then
            return True;
         end if;

         U := Underlying_Type (T);

         if No (U) then
            return True;
         elsif Is_Access_Type (U) then
            return not Is_Optional_Wrapper_Access (Base_Type (U));
         elsif Is_Elementary_Type (U) then
            return False;
         elsif Is_Optional_Wrapper (Base_Type (U)) then
            return False;
         elsif Is_Class_Wide_Type (U) or else Is_Concurrent_Type (U) then
            return True;
         elsif Present (Visited) and then Contains (Visited, Base_Type (U))
         then
            return False;
         end if;

         Append_New_Elmt (Base_Type (U), Visited);

         if Is_Array_Type (U) then
            return Has_Reference (Component_Type (U));

         elsif Is_Record_Type (U) then
            Comp := First_Component_Or_Discriminant (Base_Type (U));
            while Present (Comp) loop
               if Has_Reference (Etype (Comp)) then
                  return True;
               end if;

               Next_Component_Or_Discriminant (Comp);
            end loop;

            return False;
         end if;

         return True;
      end Has_Reference;

      --  Local variables

      Form : Entity_Id;
      Subp : Entity_Id;

   --  Start of processing for Result_May_Refer

   begin
      if not Is_Entity_Name (Name (Call))
        or else No (Entity (Name (Call)))
        or else not Is_Overloadable (Entity (Name (Call)))
      then
         return True;
      end if;

      Subp := Entity (Name (Call));
      Form := First_Formal (Subp);
      while Present (Form) loop
         if Is_Aliased (Form) then
            return True;
         end if;

         Next_Formal (Form);
      end loop;

      return Has_Reference (Etype (Call));
   end Result_May_Refer;

   -------------
   -- Root_Of --
   -------------

   function Root_Of (N : Node_Id) return Name_Root is
      P      : Node_Id := N;
      E      : Entity_Id;
      Result : Name_Root;

   begin
      loop
         case Nkind (P) is
            when N_Indexed_Component
               | N_Selected_Component
               | N_Slice
            =>
               P := Prefix (P);

            when N_Qualified_Expression
               | N_Type_Conversion
               | N_Unchecked_Type_Conversion
            =>
               P := Expression (P);

            when N_Function_Call =>
               Result.Fresh := True;
               return Result;

            when N_Explicit_Dereference =>

               --  The result of a function call, Rnn.all with
               --    Rnn : constant <access type> := F (...)'Reference;

               if Is_Entity_Name (Prefix (P))
                 and then Ekind (Entity (Prefix (P))) = E_Constant
                 and then Nkind (Parent (Entity (Prefix (P))))
                            = N_Object_Declaration
                 and then Nkind (Expression (Parent (Entity (Prefix (P)))))
                            = N_Reference
                 and then Nkind (Prefix (Expression (Parent (Entity
                            (Prefix (P)))))) = N_Function_Call
               then
                  Result.Fresh := True;
                  return Result;
               end if;

               Result.Deref := True;

               --  The root of the dereference of an optional object is the
               --  root of the optional object, otherwise it is unknown.

               if Is_Optional_Dereference (P) then
                  P := Prefix (Prefix (P));
               else
                  return Result;
               end if;

            when N_Expanded_Name
               | N_Identifier
            =>
               E := Entity (P);

               if No (E) or else not Is_Object (E) or else Is_Formal (E) then
                  return Result;

               elsif Present (Renamed_Object (E))
                 and then Nkind (Renamed_Object (E)) in N_Subexpr
               then
                  P := Renamed_Object (E);

               else
                  Result.Obj := E;
                  return Result;
               end if;

            when others =>
               return Result;
         end case;
      end loop;
   end Root_Of;

   ---------------
   -- Same_Name --
   ---------------

   function Same_Name (A, B : Node_Id) return Boolean is
      X1 : Node_Id;
      X2 : Node_Id;

   begin
      if Nkind (A) /= Nkind (B) then
         return False;
      end if;

      case Nkind (A) is
         when N_Expanded_Name
            | N_Identifier
         =>
            return Present (Entity (A))
              and then Entity (A) = Entity (B)
              and then Is_Object (Entity (A));

         when N_Selected_Component =>
            return Present (Entity (Selector_Name (A)))
              and then Entity (Selector_Name (A)) =
                         Entity (Selector_Name (B))
              and then Same_Name (Prefix (A), Prefix (B));

         when N_Explicit_Dereference =>
            return Same_Name (Prefix (A), Prefix (B));

         when N_Indexed_Component =>
            X1 := First (Expressions (A));
            X2 := First (Expressions (B));
            while Present (X1) and then Present (X2) loop
               if not Compile_Time_Known_Value (X1)
                 or else not Compile_Time_Known_Value (X2)
                 or else Expr_Value (X1) /= Expr_Value (X2)
               then
                  return False;
               end if;

               Next (X1);
               Next (X2);
            end loop;

            return No (X1)
              and then No (X2)
              and then Same_Name (Prefix (A), Prefix (B));

         when others =>
            return False;
      end case;
   end Same_Name;

   ---------------------
   -- Set_Deref_State --
   ---------------------

   procedure Set_Deref_State
     (D     : Node_Id;
      State : Deref_State;
      Slot  : Entity_Id := Empty)
   is
      Old : constant Deref_State := Deref_States.Get (D).State;
   begin
      if Old = Unregioned then
         Unregioned_Count := Unregioned_Count - 1;
      end if;

      if State = Unregioned then
         Unregioned_Count := Unregioned_Count + 1;
      end if;

      Deref_States.Set (D, (State, Slot));
   end Set_Deref_State;

   -----------------------------------------
   -- Rewrite_Optional_Conversion_Operand --
   -----------------------------------------

   procedure Rewrite_Optional_Conversion_Operand (N : Node_Id) is
      Expr : constant Node_Id   := Expression (N);
      Typ  : constant Entity_Id := Etype (N);

   begin
      if Comes_From_Source (N)
        and then Present (Typ)
        and then not Is_Overloaded (Expr)
        and then Present (Etype (Expr))
        and then Is_Optional_Wrapper (Etype (Expr))
        and then not Is_Optional_Wrapper (Root_Type (Base_Type (Typ)))
        and then
          (Is_Array_Type (Typ)
            or else Root_Type (Base_Type (Typ)) =
                      Root_Type (Optional_Designated_Type (Etype (Expr))))
      then
         Rewrite_Optional_Prefix (Expr);
      end if;
   end Rewrite_Optional_Conversion_Operand;

   ---------------------------------
   -- Rewrite_Optional_Membership --
   ---------------------------------

   function Rewrite_Optional_Membership (N : Node_Id) return Boolean is
      L   : constant Node_Id    := Left_Opnd (N);
      R   : constant Node_Id    := Right_Opnd (N);
      Loc : constant Source_Ptr := Sloc (N);
      Des : Entity_Id;
      Sub : Entity_Id;
   begin
      if Is_Overloaded (L)
        or else No (Etype (L))
        or else not Is_Optional_Type (Base_Type (Etype (L)))
        or else Is_Inline_Optional (Etype (L))
      then
         return False;
      end if;

      Des := Optional_Designated_Type (Etype (L));
      Sub := Entity (R);

      if Base_Type (Sub) /= Base_Type (Des) then
         return False;

      elsif Has_Predicates (Sub)
        or else (Sub /= Des
                  and then Sub /= Base_Type (Des)
                  and then Is_Constrained (Sub)
                  and then not Is_Constrained (Des))
      then
         Error_Msg_NE
           ("membership test of an optional object in subtype& is not yet "
            & "supported", N, Sub);
         Set_Etype (N, Standard_Boolean);
         return True;
      end if;

      if Nkind (N) = N_In then
         Rewrite (N,
           Make_Op_Ne (Loc,
             Left_Opnd  => Relocate_Node (L),
             Right_Opnd => Make_Null (Loc)));
      else
         Rewrite (N,
           Make_Op_Eq (Loc,
             Left_Opnd  => Relocate_Node (L),
             Right_Opnd => Make_Null (Loc)));
      end if;

      Analyze (N);
      return True;
   end Rewrite_Optional_Membership;

   -------------------------------------
   -- Rewrite_Optional_Set_Membership --
   -------------------------------------

   function Rewrite_Optional_Set_Membership (N : Node_Id) return Boolean is
      L    : constant Node_Id    := Left_Opnd (N);
      Loc  : constant Source_Ptr := Sloc (N);
      Alt  : Node_Id;
      Des  : Entity_Id;
      Expr : Node_Id := Empty;
      Has  : Boolean := False;
      Test : Node_Id;

      function Is_Designated_Mark (A : Node_Id) return Boolean is
        (Is_Entity_Name (A)
          and then Present (Entity (A))
          and then Is_Type (Entity (A))
          and then Base_Type (Entity (A)) = Base_Type (Des));
      --  True if A is a subtype mark of the designated type

   begin
      if No (Alternatives (N))
        or else Is_Overloaded (L)
        or else No (Etype (L))
        or else not Is_Optional_Type (Base_Type (Etype (L)))
        or else Is_Inline_Optional (Etype (L))
      then
         return False;
      end if;

      Des := Optional_Designated_Type (Etype (L));

      Alt := First (Alternatives (N));
      while Present (Alt) loop
         if Nkind (Alt) /= N_Null then
            Analyze (Alt);
         end if;

         if Is_Designated_Mark (Alt) then
            Has := True;
         end if;

         Next (Alt);
      end loop;

      if not Has then
         return False;
      end if;

      --  The left operand is evaluated once for each choice

      if not Side_Effect_Free (L) then
         Error_Msg_N
           ("membership test of an optional object with several choices "
            & "is not yet supported when the object is not a name", N);
         Error_Msg_N ("\possible fix: copy it into a constant first", N);
         Set_Etype (N, Standard_Boolean);
         return True;
      end if;

      Alt := First (Alternatives (N));
      while Present (Alt) loop
         if Is_Designated_Mark (Alt) then
            if Has_Predicates (Entity (Alt))
              or else (Entity (Alt) /= Des
                        and then Entity (Alt) /= Base_Type (Des)
                        and then Is_Constrained (Entity (Alt))
                        and then not Is_Constrained (Des))
            then
               Error_Msg_NE
                 ("membership test of an optional object in subtype& is not "
                  & "yet supported", Alt, Entity (Alt));
               Set_Etype (N, Standard_Boolean);
               return True;
            end if;

            Test :=
              Make_Op_Ne (Loc,
                Left_Opnd  => New_Copy_Tree (L),
                Right_Opnd => Make_Null (Loc));

         elsif Nkind (Alt) = N_Null then
            Test :=
              Make_Op_Eq (Loc,
                Left_Opnd  => New_Copy_Tree (L),
                Right_Opnd => Make_Null (Loc));

         else
            Test :=
              Make_Op_Eq (Loc,
                Left_Opnd  => New_Copy_Tree (L),
                Right_Opnd => New_Copy_Tree (Alt));
         end if;

         if No (Expr) then
            Expr := Test;
         else
            Expr :=
              Make_Or_Else (Loc,
                Left_Opnd  => Expr,
                Right_Opnd => Test);
         end if;

         Next (Alt);
      end loop;

      if Nkind (N) = N_Not_In then
         Expr := Make_Op_Not (Loc, Right_Opnd => Expr);
      end if;

      Rewrite (N, Expr);
      Analyze (N);
      return True;
   end Rewrite_Optional_Set_Membership;

   ------------------------------
   -- Same_Optional_Predicates --
   ------------------------------

   function Same_Optional_Predicates (T1, T2 : Entity_Id) return Boolean is
      function Origin (T : Entity_Id) return Entity_Id;
      --  The subtype whose declaration has the last predicate that applies to
      --  T, if any.

      ------------
      -- Origin --
      ------------

      function Origin (T : Entity_Id) return Entity_Id is
         E : Entity_Id := T;
      begin
         while Present (E)
           and then No (Get_Rep_Item (E, Name_Dynamic_Predicate, False))
           and then No (Get_Rep_Item (E, Name_Ghost_Predicate, False))
           and then No (Get_Rep_Item (E, Name_Predicate, False))
           and then No (Get_Rep_Item (E, Name_Static_Predicate, False))
         loop
            E := Parent_Subtype (E);
         end loop;

         return E;
      end Origin;

   --  Start of processing for Same_Optional_Predicates

   begin
      return Origin (T1) = Origin (T2);
   end Same_Optional_Predicates;

   -------------------------
   -- Source_May_Be_Owned --
   -------------------------

   function Source_May_Be_Owned (N : Node_Id) return Boolean is
      Src : constant Name_Root := Root_Of (Expression (N));
      Tgt : Name_Root;

   begin
      --  A new object (function result) is not owned by the target

      if Src.Fresh then
         return False;

      --  Formal parameters (by reference), dereferences of access values and
      --  expressions that are not names: conservatively True.

      elsif No (Src.Obj) then
         return True;

      --  A part of a stand-alone object, not reached through a dereference,
      --  is not in any owned storage.

      elsif not Src.Deref then
         return False;
      end if;

      --  The storage owned by two distinct stand-alone objects is disjoint

      Tgt := Root_Of (Name (N));

      return No (Tgt.Obj) or else Tgt.Obj = Src.Obj;
   end Source_May_Be_Owned;

   --------------------------
   -- Transient_Scope_Open --
   --------------------------

   function Transient_Scope_Open return Boolean is
   begin
      for J in reverse Scope_Stack.First .. Scope_Stack.Last loop
         declare
            S : Scope_Stack_Entry renames Scope_Stack.Table (J);
         begin
            if S.Is_Transient then
               return True;

            --  As in Exp_Ch7.Establish_Transient_Scope

            elsif S.Entity = Standard_Standard
              or else Ekind (S.Entity) in E_Entry
                                        | E_Entry_Family
                                        | E_Function
                                        | E_Package
                                        | E_Procedure
                                        | E_Subprogram_Body
            then
               return False;
            end if;
         end;
      end loop;

      return False;
   end Transient_Scope_Open;

   ----------------------------
   -- Type_May_Run_User_Code --
   ----------------------------

   function Type_May_Run_User_Code
     (Typ : Entity_Id;
      Op  : User_Code_Op) return Boolean
   is
      Visited : Elist_Id := No_Elist;

      function Check (T : Entity_Id) return Boolean;
      --  Process one type

      -----------
      -- Check --
      -----------

      function Check (T : Entity_Id) return Boolean is
         Comp : Entity_Id;
         U    : Entity_Id;

      begin
         if No (T) then
            return True;

         --  The equality of a private type is its primitive equality, which
         --  may be user-defined for the partial view (see Make_Wrapper_
         --  Bodies)

         elsif Op = Equality_Op
           and then Is_Private_Type (T)
           and then not Is_Known_Safe_Type (T)
           and then Present (Get_User_Defined_Equality (Base_Type (T)))
           and then not Is_Safe_Run_Time_Entity
                          (Get_User_Defined_Equality (Base_Type (T)))
         then
            return True;
         end if;

         U := Underlying_Type (T);

         if No (U) then
            return True;
         end if;

         U := Base_Type (U);

         --  No operation of an inert type executes user code

         if Is_Elementary_Type (U) or else Is_Inert_Type (U) then
            return False;

         elsif Present (Visited) and then Contains (Visited, U) then
            return False;
         end if;

         Append_New_Elmt (U, Visited);

         if Is_Optional_Wrapper (U) then
            return Check (Optional_Designated_Type (U));

         elsif Is_Known_Safe_Type (T) or else Is_Known_Safe_Type (U) then
            return False;

         elsif Is_Concurrent_Type (U) then
            return Op /= Equality_Op;
         end if;

         case Op is
            when Copy_Op
               | Finalize_Op
            =>
               if not Needs_Finalization (U) then
                  return False;
               elsif Is_Controlled (U) then
                  return True;
               end if;

            --  The primitive equality of a record type, if user-defined, is
            --  used for the equality of an enclosing type.

            when Equality_Op =>
               if Is_Record_Type (U)
                 and then Present (Get_User_Defined_Equality (U))
               then
                  return True;
               end if;
         end case;

         if Is_Array_Type (U) then
            return Check (Component_Type (U));

         elsif Is_Record_Type (U) then
            Comp := First_Component (U);
            while Present (Comp) loop
               if Check (Etype (Comp)) then
                  return True;
               end if;

               Next_Component (Comp);
            end loop;

            return False;
         end if;

         return True;
      end Check;

   --  Start of processing for Type_May_Run_User_Code

   begin
      return Check (Typ);
   end Type_May_Run_User_Code;

   -----------------------
   -- Undo_Inline_Check --
   -----------------------

   procedure Undo_Inline_Check (Sel : Node_Id) is
      Chk : Node_Id;
      EWA : Node_Id;
      Pfx : Node_Id;
   begin
      if Nkind (Sel) = N_Selected_Component
        and then Nkind (Prefix (Sel)) = N_Explicit_Dereference
        and then Is_Inline_Discriminant_Check (Prefix (Prefix (Sel)))
      then
         EWA := Prefix (Prefix (Sel));
         Chk := Remove_Head (Actions (EWA));
         Pfx := Relocate_Node (Prefix (Expression (EWA)));
         Set_Prefix (Sel, Pfx);
         Insert_Action (Sel, Chk);
      end if;
   end Undo_Inline_Check;

   -------------------------------------
   -- Split_Optional_Type_Declaration --
   -------------------------------------

   procedure Split_Optional_Type_Declaration (N : Node_Id) is
      T    : constant Entity_Id  := Defining_Identifier (N);
      Loc  : constant Source_Ptr := Sloc (T);
      Prev : constant Entity_Id  := Current_Entity_In_Scope (T);

      function Check_Name (Nod : Node_Id) return Traverse_Result;
      --  Report an error if Nod is a use of the name of T

      ----------------
      -- Check_Name --
      ----------------

      function Check_Name (Nod : Node_Id) return Traverse_Result is
      begin
         if Nkind (Nod) = N_Identifier
           and then Chars (Nod) = Chars (T)
           and then not
             (Nkind (Parent (Nod)) in N_Expanded_Name
                                    | N_Parameter_Association
                                    | N_Selected_Component
               and then Selector_Name (Parent (Nod)) = Nod)
         then
            Error_Msg_NE
              ("type& cannot be used before end of its declaration", Nod, T);
         end if;

         return OK;
      end Check_Name;

      procedure Check_Names is new Traverse_Proc (Check_Name);

      --  Local variables

      Asp      : Node_Id;
      Next_Asp : Node_Id;
      V_Decl   : Node_Id;
      V_Id     : Entity_Id;

   --  Start of processing for Split_Optional_Type_Declaration

   begin
      --  Two cases in which the null inclusion is ignored after the error

      if GNATprove_Mode then
         Error_Msg_N
           ("null inclusion is not supported in formal verification mode", N);
         Set_Null_Inclusion_Present (N, False);
         return;
      end if;

      --  A null or T for the partial view was accepted before it was known
      --  that T includes null (see Check_Wrapped_Type).

      if Present (Prev)
        and then Is_Incomplete_Or_Private_Type (Prev)
        and then Present (Optional_Wrapper (Prev))
      then
         Error_Msg
           ("null inclusion is not yet supported for a type whose full "
            & "view includes null", Sloc (Optional_Wrapper (Prev)));
      end if;

      if Present (Discriminant_Specifications (N)) then
         Error_Msg_N
           ("elementary or array type cannot have discriminants",
            Defining_Identifier (First (Discriminant_Specifications (N))));
         Set_Discriminant_Specifications (N, No_List);
      end if;

      Null_Inclusions_Used := True;

      --  T is not declared yet when the definition is analyzed: another entity
      --  with this name would be found. (There is no name in an enumeration
      --  type definition, but its End_Label. The parent subtype of a derived
      --  type has been found already, and may have the same name.)

      if Nkind (Type_Definition (N)) = N_Derived_Type_Definition then
         if Nkind (Subtype_Indication (Type_Definition (N))) =
              N_Subtype_Indication
         then
            Check_Names
              (Constraint (Subtype_Indication (Type_Definition (N))));
         end if;

      elsif Nkind (Type_Definition (N)) /= N_Enumeration_Type_Definition then
         Check_Names (Type_Definition (N));
      end if;

      V_Id :=
        Make_Defining_Identifier (Loc, New_External_Name (Chars (T), "NV"));
      V_Decl :=
        Make_Full_Type_Declaration (Loc,
          Defining_Identifier => V_Id,
          Type_Definition     => Type_Definition (N));

      Insert_Before (N, V_Decl);
      Split_Value_Type := V_Id;
      Analyze (V_Decl);
      Split_Value_Type := Empty;
      Set_Is_Internal (V_Id);

      Set_Type_Definition (N, Make_Inline_Definition (V_Id, Loc));

      --  Some aspects apply to the values: move them to V_Decl, to be analyzed
      --  once T is declared (see Complete_Optional_Type_Declaration). The
      --  others are, or could be, about the objects. On the wrong type of the
      --  two, they could be ignored without an error.

      if No (Aspect_Specifications (N)) then
         return;
      end if;

      Asp := First (Aspect_Specifications (N));
      while Present (Asp) loop
         Next_Asp := Next (Asp);

         if Get_Aspect_Id (Asp) in Aspect_Default_Value
                                 | Aspect_Dynamic_Predicate
                                 | Aspect_Machine_Radix
                                 | Aspect_Predicate
                                 | Aspect_Predicate_Failure
                                 | Aspect_Small
                                 | Aspect_Static_Predicate
         then
            Rename_Current_Instance (Expression (Asp), T, V_Id);

         else
            Error_Msg_Name_1 := Chars (Identifier (Asp));
            Error_Msg_N
              ("aspect % is not yet supported for a type that includes null",
               Asp);
            Remove (Asp);
         end if;

         Asp := Next_Asp;
      end loop;

      Set_Aspect_Specifications (V_Decl, Aspect_Specifications (N));
      Set_Aspect_Specifications (N, No_List);
   end Split_Optional_Type_Declaration;

   ------------------------------------
   -- Unsupported_Optional_Attribute --
   ------------------------------------

   function Unsupported_Optional_Attribute (N : Node_Id) return Boolean is
      P : constant Node_Id := Prefix (N);
      T : Entity_Id;

   begin
      if not Null_Inclusions_Used
        or else Nkind (N) /= N_Attribute_Reference
        or else Get_Attribute_Id (Attribute_Name (N)) not in
                  Attribute_Image
                | Attribute_Img
                | Attribute_Input
                | Attribute_Output
                | Attribute_Put_Image
                | Attribute_Read
                | Attribute_Wide_Image
                | Attribute_Wide_Wide_Image
                | Attribute_Write
      then
         return False;
      end if;

      if Is_Entity_Name (P) and then Is_Type (Entity (P)) then
         T := Entity (P);
      else
         T := Etype (P);
      end if;

      return Present (T)
        and then Has_Default_Optional_Part
                   (T, Get_Attribute_Id (Attribute_Name (N)));
   end Unsupported_Optional_Attribute;

   ---------------------------------
   -- Unsupported_Optional_Clause --
   ---------------------------------

   function Unsupported_Optional_Clause (Nam : Node_Id) return Boolean is
      Clause : constant Node_Id := Parent (Nam);
      V      : Entity_Id;

   begin
      if Is_Entity_Name (Nam)
        and then Present (Entity (Nam))
        and then Is_Type (Entity (Nam))
        and then Is_Inline_Optional (Entity (Nam))
        and then Present (Declared_Optional_Type (Entity (Nam)))
      then
         if Declared_Optional_Type (Entity (Nam)) = Entity (Nam)
           and then
             (Nkind (Clause) = N_Enumeration_Representation_Clause
               or else (Nkind (Clause) = N_Attribute_Definition_Clause
                         and then Chars (Clause) in Name_Machine_Radix
                                                  | Name_Small))
         then
            V := Optional_Value_Type (Entity (Nam));
            Rewrite (Nam, New_Occurrence_Of (V, Sloc (Nam)));
            return V = Any_Type;
         end if;

         Error_Msg_N
           ("representation clause is not yet supported for a type that "
            & "includes null", Nam);
         return True;
      end if;

      return False;
   end Unsupported_Optional_Clause;

   ---------------------------------
   -- Unsupported_Optional_Pragma --
   ---------------------------------

   function Unsupported_Optional_Pragma (N : Node_Id) return Boolean is
      Prag_Id : constant Pragma_Id := Get_Pragma_Id (N);

      function Is_Reserved_Name (Arg : Node_Id) return Boolean;
      --  True if the identifier in argument Arg is not the name of an entity,
      --  but of a convention, a check or a form of alignment.

      ----------------------
      -- Is_Reserved_Name --
      ----------------------

      function Is_Reserved_Name (Arg : Node_Id) return Boolean is
      begin
         if Prag_Id not in Pragma_Component_Alignment
                         | Pragma_Convention
                         | Pragma_Export
                         | Pragma_External
                         | Pragma_Import
                         | Pragma_Interface
                         | Pragma_Suppress
                         | Pragma_Unsuppress
         then
            return False;

         elsif Chars (Arg) = No_Name then
            return Arg = First (Pragma_Argument_Associations (N));

         else
            return Chars (Arg) in Name_Convention | Name_Form;
         end if;
      end Is_Reserved_Name;

      --  Local variables

      Arg : Node_Id;
      E   : Entity_Id;

   --  Start of processing for Unsupported_Optional_Pragma

   begin
      if not Null_Inclusions_Used
        or else Prag_Id in Pragma_Annotate
                         | Pragma_Obsolescent
                         | Pragma_Unmodified
                         | Pragma_Unreferenced
                         | Pragma_Unused
                         | Pragma_Warnings
      then
         return False;
      end if;

      --  The identifiers in the following pragmas are not names of entities

      if Prag_Id in Pragma_Assertion_Level
                  | Pragma_Assertion_Policy
                  | Pragma_Assume_No_Invalid_Values
                  | Pragma_Check
                  | Pragma_Check_Name
                  | Pragma_Check_Policy
                  | Pragma_Convention_Identifier
                  | Pragma_Debug_Policy
                  | Pragma_Default_Scalar_Storage_Order
                  | Pragma_Elaboration_Checks
                  | Pragma_Extensions_Allowed
                  | Pragma_External_Name_Casing
                  | Pragma_Ignore_Pragma
                  | Pragma_Interrupt_State
                  | Pragma_License
                  | Pragma_List
                  | Pragma_Locking_Policy
                  | Pragma_Loop_Optimize
                  | Pragma_Optimize
                  | Pragma_Optimize_Alignment
                  | Pragma_Overflow_Mode
                  | Pragma_Partition_Elaboration_Policy
                  | Pragma_Priority_Specific_Dispatching
                  | Pragma_Profile
                  | Pragma_Profile_Warnings
                  | Pragma_Queuing_Policy
                  | Pragma_Rename_Pragma
                  | Pragma_Restriction_Warnings
                  | Pragma_Restrictions
                  | Pragma_SPARK_Mode
                  | Pragma_Style_Checks
                  | Pragma_System_Name
                  | Pragma_Task_Dispatching_Policy
                  | Pragma_Unevaluated_Use_Of_Old
                  | Pragma_Validity_Checks
                  | Pragma_Wide_Character_Encoding
      then
         return False;
      end if;

      --  The other pragmas with such an argument specify an aspect of the
      --  type, whose name must be a direct name in the same declarative part
      --  (or suppress checks, which has no effect in other scopes).

      Arg := First (Pragma_Argument_Associations (N));
      while Present (Arg) loop
         if Nkind (Expression (Arg)) = N_Identifier
           and then not Is_Reserved_Name (Arg)
         then
            E := Current_Entity_In_Scope (Expression (Arg));

            if Present (E)
              and then Is_Type (E)
              and then Is_Inline_Optional (E)
              and then Declared_Optional_Type (E) = E
            then
               --  A predicate applies to the values, like the aspect

               if Prag_Id in Pragma_Predicate | Pragma_Predicate_Failure
                 and then Arg = First (Pragma_Argument_Associations (N))
                 and then Optional_Value_Type (E) /= Any_Type
               then
                  Rename_Current_Instance (N, E, Optional_Value_Type (E));
                  return False;
               end if;

               Error_Msg_Name_1 := Pragma_Name (N);
               Error_Msg_N
                 ("pragma % is not yet supported for a type that includes "
                  & "null", Expression (Arg));
               return True;
            end if;
         end if;

         Next (Arg);
      end loop;

      return False;
   end Unsupported_Optional_Pragma;

   --------------------------------------
   -- Valid_Scalar_Optional_Conversion --
   --------------------------------------

   function Valid_Scalar_Optional_Conversion
     (N           : Node_Id;
      Target      : Entity_Id;
      Operand     : Node_Id;
      Report_Errs : Boolean) return Boolean
   is
      From : constant Entity_Id := Etype (Operand);
      T2   : constant Entity_Id := Optional_Value_Type (Target);
      T1   : constant Entity_Id :=
        (if Is_Inline_Optional (From) then Optional_Value_Type (From)
         else Base_Type (From));

      function Error (Msg : String) return Boolean;
      --  Post Msg about the conversion to Target, and return False

      function Never_Fails return Boolean;
      --  True if every value of T1 can be converted to T2 and back, without
      --  any check nor loss of precision

      -----------
      -- Error --
      -----------

      function Error (Msg : String) return Boolean is
      begin
         if Report_Errs then
            Error_Msg_NE (Msg, N, Target);
         end if;

         return False;
      end Error;

      -----------------
      -- Never_Fails --
      -----------------

      function Never_Fails return Boolean is
      begin
         if Root_Type (Base_Type (T1)) /= Root_Type (Base_Type (T2))
           or else Has_Predicates (T2)
         then
            return False;

         elsif Is_Fixed_Point_Type (T2) then
            return Small_Value (T1) = Small_Value (T2)
              and then In_Subrange_Of (T1, T2, Fixed_Int => True);

         else
            return In_Subrange_Of (T1, T2);
         end if;
      end Never_Fails;

      --  Local variables

      Call   : Node_Id;
      Formal : Entity_Id;
      Opnd   : Node_Id := Operand;
      Outer  : Node_Id := N;

   --  Start of processing for Valid_Scalar_Optional_Conversion

   begin
      if not Is_Convertible_Value (T2, T1) then
         return Error ("illegal operand for conversion to}");

      elsif Nkind (N) /= N_Type_Conversion then
         return True;
      end if;

      --  Find the actual parameter that N, or its value, is a view of

      while Nkind (Parent (Outer)) = N_Type_Conversion
        or else (Is_Inline_Value (Parent (Outer))
                  and then Prefix (Parent (Outer)) = Outer)
      loop
         Outer := Parent (Outer);
      end loop;

      Find_Actual (Outer, Formal, Call);

      if No (Formal) or else Ekind (Formal) = E_In_Parameter then
         return True;
      end if;

      --  For <null or S2> (S2 (X)), see Convert_Scalar_Optional_Operand

      if not Is_Inline_Optional (From) then
         return Error
           ("view conversion of a scalar object to} is not yet supported");
      end if;

      --  Exp_Ch6.Expand_Actuals only deals with one conversion

      while Is_Inline_Value (Opnd) loop
         Opnd := Prefix (Opnd);
      end loop;

      if Outer /= N or else Nkind (Opnd) = N_Type_Conversion then
         return Error ("nested view conversion to} is not yet supported");

      elsif Is_Entry (Scope (Formal)) then
         return Error
           ("view conversion to} is not yet supported in an entry call");

      --  No copy is possible: see Exp_Ch6.Expand_Actuals.Is_Legal_Copy

      elsif Is_Aliased (Formal)
        or else Is_By_Reference_Type (Etype (Formal))
        or else Mechanism (Formal) = By_Reference
      then
         return Error
           ("view conversion to} is not supported for a parameter that is "
            & "passed by reference");

      --  An out formal of an optional subtype has the value of the actual at
      --  the start of the call, as for an access type (RM 6.4.1(12)), without
      --  a check. The value must be representable.

      elsif Ekind (Formal) = E_Out_Parameter and then not Never_Fails then
         if Root_Type (Base_Type (T1)) /= Root_Type (Base_Type (T2)) then
            return Error
              ("view conversion to} is not yet supported for an out "
               & "parameter: the types are not derived from the same type");
         else
            return Error
              ("view conversion to} is not supported for an out parameter: "
               & "its initial value could be out of range");
         end if;
      end if;

      return True;
   end Valid_Scalar_Optional_Conversion;

   ------------------------------
   -- Value_Range_Check_Needed --
   ------------------------------

   function Value_Range_Check_Needed
     (D : Entity_Id;
      P : Entity_Id) return Boolean
   is
      T   : Entity_Id := D;
      Def : Node_Id;

   begin
      --  Nothing to check if no derivation from P to D has a constraint (a
      --  NaN is not in the range of a floating-point type)

      loop
         T := First_Subtype (T);

         if Base_Type (T) = Base_Type (P) then
            return False;
         end if;

         Def := Original_Node (Parent (T));

         exit when Nkind (Def) /= N_Full_Type_Declaration
           or else Nkind (Type_Definition (Def)) /= N_Derived_Type_Definition;

         Def := Subtype_Indication (Type_Definition (Def));

         exit when not Is_Entity_Name (Def)
           or else First_Subtype (Entity (Def)) /= Entity (Def);

         T := Entity (Def);
      end loop;

      return not In_Subrange_Of (P, D);
   end Value_Range_Check_Needed;

   -----------------
   -- Verify_Pins --
   -----------------

   procedure Verify_Pins is

      --  The verdicts of the verifier on a dereference (see the spec)

      type Verdict is
        (V_Pinned,
         V_E1,
         V_E2,
         V_Copy_In,
         V_E5,
         V_Null_Check,
         V_Fresh,
         V_Facts,
         V_No_Region_Needed,
         V_Support,
         V_Suppressed,
         V_Not_A_Reference,
         V_Rejected);

      Counts : array (Verdict) of Nat;
      --  The number of dereferences of each verdict in the current unit

      Inline_Check_Rejections : Nat := 0;
      --  The number of names through an inline discriminant check rejected
      --  in the current unit (see Judge_Inline_Check)

      Rejected     : Elist_Id;
      Reasons      : Elist_Id;
      Reject_Calls : Elist_Id;
      Reject_Facts : Elist_Id;

      Last_Fact : Node_Id := Empty;
      --  The earliest fact of the last dereference whose lifetime has a call
      --  that may execute user code (for -gnatd_O)

      Foreign_Children : Elist_Id := No_Elist;
      --  Pairs (node, construct) of the nodes reached by the traversal of
      --  the current unit through a construct that is not their parent
      --  The dereferences rejected in the current unit, and the reasons
      --  (for -gnatd_O): an integer literal node, 1 = a pinned dereference
      --  with no window, 5 = whose pointer was captured before a call, 6 =
      --  whose pin is removed in the base of its window (not after a call
      --  with an elementary result), 2 = a
      --  pinned dereference whose pin is removed before a call of its
      --  window, 3 = an elided dereference (E2) with more than one call in
      --  its window, 4 = a dereference with no pin and a call in its window
      --  (or no known window), 7 = a dereference reached more than once
      --  (or through a construct that is not its parent) and not pinned
      --  before the construct, 8 = such a dereference whose pin may be
      --  removed before the end of its scope, 9 = a pinned dereference that
      --  relies on a fact established before its pin with a call that may
      --  execute user code in between, 10 = a pinned dereference whose name
      --  depends on a discriminant that may change in place, with such a
      --  call between its checks and the end of the reference (see
      --  Mutable_Dependent); and the call found in the lifetime (in
      --  Reject_Calls, the dereference itself if none)

      type Cache_Header is range 0 .. 1023;

      function Cache_Hash (N : Node_Id) return Cache_Header is
        (Cache_Header (N mod 1024));

      package Windows is new GNAT.HTable.Simple_HTable
        (Header_Num => Cache_Header,
         Element    => Elist_Id,
         No_Element => No_Elist,
         Key        => Node_Id,
         Hash       => Cache_Hash,
         Equal      => "=");
      --  The window computed for a start node (see Window). The first
      --  Base_Counts.Get (Start) elements are the base of the window.

      package Base_Counts is new GNAT.HTable.Simple_HTable
        (Header_Num => Cache_Header,
         Element    => Int,
         No_Element => -1,
         Key        => Node_Id,
         Hash       => Cache_Hash,
         Equal      => "=");
      --  The number of elements of the base of the window of a start node,
      --  or 0 if it has no window (the dereference cannot be judged), or -1
      --  if the window has not been computed yet

      package Call_Counts is new GNAT.HTable.Simple_HTable
        (Header_Num => Cache_Header,
         Element    => Int,
         No_Element => -1,
         Key        => Node_Id,
         Hash       => Cache_Hash,
         Equal      => "=");
      --  The number of calls that may execute user code in a root of a
      --  window, at most 2 (-1 if not computed yet)

      package Carrier_Sets is new GNAT.HTable.Simple_HTable
        (Header_Num => Cache_Header,
         Element    => Elist_Id,
         No_Element => No_Elist,
         Key        => Node_Id,
         Hash       => Cache_Hash,
         Equal      => "=");
      --  The objects that may hold a reference derived from a start node
      --  (see Window and Declared_Carrier)

      package Root_Pins is new GNAT.HTable.Simple_HTable
        (Header_Num => Cache_Header,
         Element    => Elist_Id,
         No_Element => No_Elist,
         Key        => Node_Id,
         Hash       => Cache_Hash,
         Equal      => "=");
      --  The pins of the current unit, keyed by the object from which the
      --  pointer they pin is read (see Pointer_Root): triples (pin, slot,
      --  dereference) where pin is the call to Pin of a pinned dereference
      --  (see Verified_Slot) or the declaration of a hoisted pin (see
      --  Hoisted_Slot)

      function Calls_In
        (W      : Elist_Id;
         From   : Pos := 1;
         To     : Nat := Nat'Last;
         Exempt : Elist_Id := No_Elist;
         No_Rel : Boolean := False) return Nat;
      --  The number of calls that may execute user code in the roots of window
      --  W from position From to position To, at most 2. If Exempt is not
      --  empty, it is the only object that holds a reference (see Window), of
      --  an optional wrapper type or of a type with optional parts, and a call
      --  to the Adjust procedure of the wrapper or to the deep adjustment
      --  procedure of the type on it is not counted: that call pins the blocks
      --  that the object designates (a bitwise copy) before any user code runs
      --  (see Make_Wrapper_Bodies and Pin_ Adjusted_Parts), and copies them,
      --  so that the object then owns its own copies (this is the bitwise copy
      --  and the adjustment that initialize a temporary from a name, see
      --  Capture_Assignment_Source). If No_Rel is True, a call to the release
      --  procedure of the access type of an optional wrapper is not counted
      --  either: it runs only for a block that has been detached while pinned
      --  (see Make_Unpin_Statements), which requires a call that may execute
      --  user code before.

      function Exempt_Adjust (Start : Node_Id) return Elist_Id;
      --  Return the Exempt argument of Calls_In for the window of Start: its
      --  set of objects if it is a single object of an optional wrapper type
      --  (or No_Elist)

      procedure Classify (D : Node_Id);
      --  Give its verdict to dereference D

      function Declared_Carrier (M : Node_Id) return Entity_Id;
      --  If M declares (or, for an assignment, sets) an object that may hold
      --  a reference derived from the expression of M (a renaming, an object
      --  of an access type, or any object made by the compiler: a pointer, an
      --  address, or a bound or a discriminant used later to access the
      --  block), return that object, otherwise Empty. A source object of a
      --  type that is not an access type holds a copy of the value.

      function Contains_Block_Access (M : Node_Id) return Boolean;
      --  True if M contains a dereference of a value of the access type of
      --  an optional wrapper (other than for the address of a block)

      function Is_Fact_Value (B : Node_Id) return Boolean;
      --  B declares or sets an object of an elementary type (not an access
      --  type) made by the compiler. True if its value is a bound, a length
      --  or a discriminant (a property of a block that the checks of the
      --  accesses to it rely upon); otherwise it is a copy of data.

      function Has_Fact_Use (E : Entity_Id; L : Elist_Id) return Boolean;
      --  E is an object of an elementary type (not an access type) made by
      --  the compiler. True if one of the statements or declarations of L
      --  uses E as a fact that an access to a block may rely upon: in a
      --  check (a raise statement with a condition), in a constraint, a
      --  range or a subtype (other than the range of a loop parameter
      --  specification, whose values are only copied: the indexed
      --  components in the loop are checked against the bounds of the
      --  array where they are evaluated, as Fact tests show), or as an
      --  index or slice range. Otherwise E holds a value only (the old value
      --  of the target of an assignment, an operand), which no access
      --  relies upon.

      procedure Judge_Inline_Check (D : Node_Id);
      --  D is the dereference of the reference made by an inline discriminant
      --  check (see Inline_Discriminant_Check). Reject the name of which D is
      --  a prefix if it is captured by reference (renamed) and a call that
      --  may execute user code comes between the capture and the last use of
      --  the reference: the call could change the discriminant.

      function In_Support_Body (D : Node_Id) return Boolean;
      --  True if D is in the body of one of the subprograms of an optional
      --  wrapper (Adjust, Finalize, equality) or in the release procedure of
      --  its access type: these take their pins explicitly (see Make_
      --  Wrapper_Bodies).

      function Is_Boundary (N : Node_Id) return Boolean;
      --  N is a member of a list. True if N is a statement or declaration
      --  (or pragma) of a sequence of statements or of a declarative list,
      --  not an action of an expression or a component of an expression.

      function Pinned_Slot (D : Node_Id) return Entity_Id;
      --  If dereference D has the exact shape of a pinned dereference (see
      --  Verified_Slot) or of a dereference pinned before the construct (see
      --  Hoisted_Slot), return the object that holds its pin, otherwise
      --  Empty

      function Pin_Of_Fresh_Pointer (D : Node_Id) return Boolean;
      --  D is a pinned dereference. True if the pointer pinned is read from
      --  the optional object (the component of a wrapper) where the pin is
      --  taken, not from an object that captured it before (which a call
      --  may have released in between).

      function Pointer_Origin (D : Node_Id) return Node_Id;
      --  Return the node from which the window of dereference D starts: D
      --  itself if its prefix reads the pointer from an optional object (the
      --  component of a wrapper), the declaration of the object if its prefix
      --  is an object of the compiler that holds the pointer, or Empty if
      --  the origin of the pointer is unknown

      function References_Any (M : Node_Id; Set : Elist_Id) return Boolean;
      --  True if M contains a reference to one of the entities of Set

      function References_Any_List
        (L   : List_Id;
         Set : Elist_Id) return Boolean;
      --  True if a node of L contains a reference to one of the entities of
      --  Set

      function Suppressed_At (D : Node_Id) return Boolean;
      --  True if the interference check is suppressed at D: the innermost
      --  pragma Suppress or Unsuppress of Interference_Check or All_Checks
      --  that applies to D (in an enclosing declarative part, before D, or
      --  in the configuration pragmas of the unit), or else the switches
      --  and the configuration pragmas of the compilation

      function Unpins_In_Base_OK
        (W    : Elist_Id;
         Base : Nat;
         Slot : Entity_Id;
         D    : Node_Id) return Boolean;
      --  D is a pinned dereference whose pin is held in Slot. True unless
      --  the base of its window W (its first Base roots) removes the pin
      --  (outside a subprogram body), other than right after a function
      --  call whose result is of an elementary type other than an access
      --  type and that contains D in an actual (see Process_Pin_Region.
      --  Unpin_After_Call): its result is a copy, and the reference passed
      --  dies when the call returns.

      function Unpinned_In (W : Elist_Id; From : Nat; Slot : Entity_Id)
        return Nat;
      --  Return the position of the first root of window W from position
      --  From that removes the pin recorded in Slot (see Make_Unpin_
      --  Statements), or 0 if there is none

      procedure Verify_Tree (Root : Node_Id; Counting : Boolean);
      --  Give their verdicts to the dereferences of Root, skipping the parts
      --  that are not code (generic units, default expressions, aspect
      --  specifications, pragmas). If Counting, only count the number of
      --  times each node is reached (see Reach_Counts) and record the pins
      --  of each slot (see Slot_Pins).

      function Window (Start : Node_Id) return Elist_Id;
      --  Return the window of Start (a dereference or the declaration of an
      --  object that holds a pointer): the roots of the trees whose code runs
      --  while the references derived from Start (the pointer, an address,
      --  bounds, discriminants and the facts established from them) can
      --  still be used, or No_Elist if no such bound is known. Going up from
      --  Start:

      --    * A condition of an if, elsif, exit or while statement, the
      --      selector of a case statement, or the range of a loop parameter
      --      specification: their values are elementary copies (RM 5.3(5),
      --      5.4(11), 5.5(9), 5.7(4)); the window is the expression and its
      --      condition actions.

      --    * Otherwise the innermost statement or declaration B (see Is_
      --      Boundary) that contains Start. If B declares or sets an object
      --      that may hold a reference (see Declared_Carrier), the window
      --      extends to the last statement or declaration that follows B
      --      (in its list, then in the statements of its block or body, ...)
      --      and refers to that object or to another such object declared
      --      from it, each included whole.

      --  The base of the window (B, or the expression and its actions) is
      --  evaluated before the rest of the window (the extension).

      --  Lifetime of a reference (the rule applied to every dereference that
      --  is not pinned, whatever the expander recorded for it, and to the
      --  part of the lifetime of a pinned dereference that precedes its pin):

      --  The reference derived from a dereference D lives from the earliest
      --  thing D relies upon (its facts, see Earliest_Fact: the load of the
      --  pointer, the access, index, length, range and discriminant checks,
      --  the bounds and discriminants captured in constants, all of which are
      --  actions that mention the pointer of D) to its last use (see
      --  Reference_Ends: the read of an elementary value, the end of a call
      --  to which it is passed by reference, the last use of an object that
      --  holds it). No call that may execute user code may execute in that
      --  interval, in any order of evaluation that the language allows (see
      --  Before and Loop_Between): otherwise D must be pinned across it.

      type Lifetime_Result is record
         OK   : Boolean;
         Call : Node_Id;
      end record;
      --  The verdict of the lifetime rule: OK, or the first call that may
      --  execute user code in the lifetime (Empty if the lifetime cannot be
      --  determined)

      function Before (A, B : Node_Id) return Boolean
        renames Evaluated_Before;

      function Between
        (C     : Node_Id;
         Final : Boolean;
         F     : Node_Id;
         E     : Node_Id) return Boolean;
      --  True if C (a call, or the end of block C if Final) may be evaluated
      --  after F has been evaluated and before E is complete. The parts of
      --  a construct that the language evaluates in an arbitrary order are
      --  evaluated one after the other, without overlap (RM 1.1.4(18)), so C
      --  can come in between only if it is in the innermost construct that
      --  contains F and E, or if a loop contains C and E but not F.

      function Canonical (N : Node_Id) return Node_Id;
      --  N without the qualifications and conversions, with an object made
      --  by the compiler to hold a pointer (Rnn : constant TNIR := P, or the
      --  expression with actions of a pin, see Pin_Dereference) replaced by
      --  its initial value

      procedure Collect_Calls
        (Root   : Node_Id;
         Calls  : Elist_Id;
         Finals : Elist_Id);
      --  Append to Calls the calls that may execute user code in Root, and to
      --  Finals the blocks of Root (or Root itself) whose finalizer may
      --  execute user code (it runs at the end of the block)

      function Is_Repin_Release (N : Node_Id) return Boolean;
      --  True if N is the if statement that removes the previous pin of the
      --  slot of a pinned dereference in a loop and releases the block if it
      --  was detached while pinned (see Make_Unpin_Statements and Pin_
      --  Dereference), and the loop has no other call that may execute user
      --  code: the block cannot have been detached

      function Dominates (A, B : Node_Id) return Boolean;
      --  True if A is evaluated before B whenever B is evaluated (in the same
      --  execution of their common construct)

      function Earliest_Fact
        (D        : Node_Id;
         Ptr      : Node_Id;
         Pinned   : Boolean;
         Top      : out Node_Id;
         Top_Fact : out Node_Id) return Node_Id;
      --  Return the earliest action that mentions the pointer Ptr of D (see
      --  Mentions) among the actions that are evaluated before D for the
      --  construct that contains D: the members of the lists that precede
      --  the members that contain D, going up to the innermost statement or
      --  declaration that comes from source, whose preceding actions (made
      --  for it, after the previous statement or declaration that comes from
      --  source) are included; or Empty if there is none. The checks of an
      --  access in a loop are made in the loop, so the range of a for loop
      --  is not a fact of the accesses in it (but an object declared before
      --  the loop that holds a reference is, see Lifetime_OK). If Pinned,
      --  the access checks of Ptr are not included (a pin checks again).
      --  Top is the member of
      --  the outermost list examined that contains D, Top_Fact the earliest
      --  member of that list that contains a fact (or Top).

      function Facts_Before_Pin_OK
        (D   : Node_Id;
         Pin : Node_Id;
         Ptr : Node_Id) return Lifetime_Result;
      --  D is a pinned dereference, Pin the node that pins its block first
      --  (the call to Pin, or the declaration of a hoisted pin). Check that
      --  no call that may execute user code can execute between the earliest
      --  fact of D and Pin

      function Following (B : Node_Id) return Elist_Id;
      --  Return the statements and declarations that follow B and may
      --  refer to an object declared by B, in the order of execution

      function Mutable_Dependent (D : Node_Id) return Boolean;
      --  True if the name of which dereference D is a prefix (up to the next
      --  dereference) goes through a component that depends on a
      --  discriminant that may change in place (RM 3.7.2(4)): a component
      --  of a variant part of a record object whose subtype is not
      --  constrained, other than a component of an optional wrapper type
      --  dereferenced next (whose pin checks the discriminant again, see
      --  Pin_Dereference), or an indexed component or slice of an array
      --  component whose bounds depend on such a discriminant. A pin does
      --  not prevent such a change (the block is neither released nor
      --  replaced): the checks made before a call that may execute user
      --  code would then be stale (review 11, item 3).

      function Mutable_Facts_OK
        (D   : Node_Id;
         Ptr : Node_Id) return Lifetime_Result;
      --  D is a pinned dereference for which Mutable_Dependent holds, Ptr
      --  its pointer. Check that no call that may execute user code can
      --  execute between the earliest action before D that reads a
      --  discriminant through a name that may denote Ptr (a discriminant
      --  check, a discriminant or a bound captured in a constant, also
      --  through a pinned dereference) and the ends of the reference (see
      --  Reference_Ends)

      function Hoisted_Slot (D : Node_Id; Pin : out Node_Id) return Entity_Id;
      --  If the prefix of dereference D is an object Tmp declared and pinned
      --  before the construct (see Process_Pin_Region.Hoist_Pin), with the
      --  exact shape made there, return the slot of the pin and set Pin to
      --  the declaration of Tmp, otherwise Empty

      function In_Shared_Subtree (D : Node_Id) return Boolean;
      --  True if D has been reached more than once by the traversal of the
      --  unit, or if one of the nodes of its chain of parents has not been
      --  reached (D is then in a subtree shared by two constructs, or its
      --  parent is not the construct through which it is reached): its
      --  context cannot be found by going up from D

      function Lifetime_OK (D : Node_Id) return Lifetime_Result;
      --  Apply the lifetime rule to dereference D, not pinned

      function Loop_Between (X, C, F : Node_Id) return Boolean;
      --  True if a loop contains X and C but not F (C may then execute in an
      --  iteration before the one in which X is evaluated, after F)

      function Mentions
        (M           : Node_Id;
         Ptr         : Node_Id;
         Skip_Pinned : Boolean := False) return Boolean;
      --  True if M contains a name that may denote the pointer Ptr (see
      --  Similar_Name). If Skip_Pinned, the prefixes of the pinned
      --  dereferences of M are not examined (the pointer read there is
      --  pinned and checked again)

      function Pin_Call_Of (D : Node_Id) return Node_Id;
      --  The call to Pin in the prefix of a pinned dereference D

      function Pointer_Of (D : Node_Id) return Node_Id;
      --  The canonical name of the pointer dereferenced by D

      function Pointer_Root (Ptr : Node_Id) return Entity_Id;
      --  The object from which the pointer Ptr (canonical) is read, or Empty

      function Same_Pointer (A, B : Node_Id) return Boolean;
      --  True if names A and B, made canonical, denote the same pointer
      --  whenever both are evaluated while the block it designates is
      --  pinned: Same_Name, except that the indexes may also be the same
      --  constant

      function Unpinned_Between (Slot : Entity_Id; A, B : Node_Id)
        return Boolean;
      --  True if the pin held in Slot may be removed (Slot := null) after A
      --  and before B
      --  The canonical name of the pointer dereferenced by D

      procedure Reference_Ends
        (R      : Node_Id;
         Ends   : Elist_Id;
         Exempt : Elist_Id;
         Extra  : Elist_Id;
         Depth  : Nat;
         Known  : in out Boolean);
      --  R is a node whose value is (or designates a part of) a block: a
      --  dereference, or a reference to an object that holds such a value.
      --  Append to Ends the nodes after whose evaluation the reference is no
      --  longer used: the read of an elementary value, a call to which it is
      --  passed by reference, the statement that copies it, or, for an object
      --  that holds it, the ends of all the uses of that object (Known is set
      --  to False if they cannot be determined). Append to Exempt the calls
      --  to the adjustment of such an object made by the compiler (which pin
      --  the blocks the object designates before any user code runs, see
      --  Calls_In), and to Extra the statements and declarations that follow
      --  the construct and use such an object.

      function Similar_Name (A, B : Node_Id) return Boolean;
      --  True if names A and B may denote the same object: Same_Name, except
      --  that the expressions of indexed components and slices are ignored,
      --  and that both are first made canonical (see Canonical)

      function Verified_Slot (D : Node_Id) return Entity_Id;
      --  If the prefix of dereference D has the exact shape made by Pin_
      --  Dereference (the pointer is captured in Tmp, Tmp is pinned and
      --  stored in a slot in the actions), return the slot, otherwise Empty

      --------------
      -- Calls_In --
      --------------

      function Calls_In
        (W      : Elist_Id;
         From   : Pos := 1;
         To     : Nat := Nat'Last;
         Exempt : Elist_Id := No_Elist;
         No_Rel : Boolean := False) return Nat
      is
         Count : Nat;
         Root  : Node_Id;

         procedure Scan_List (L : List_Id);
         --  Scan the nodes of L

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Process one node

         procedure Scan is new Traverse_Proc (Visit);

         ---------------
         -- Scan_List --
         ---------------

         procedure Scan_List (L : List_Id) is
            Nod : Node_Id;
         begin
            if Present (L) then
               Nod := First (L);
               while Present (Nod) and then Count < 2 loop
                  Scan (Nod);
                  Next (Nod);
               end loop;
            end if;
         end Scan_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Count >= 2 then
               return Abandon;
            end if;

            if Is_User_Code_Node (Nod) then
               declare
                  Subp : Entity_Id := Empty;
                  Typ  : Entity_Id;
               begin
                  if Nkind (Nod) = N_Procedure_Call_Statement
                    and then Is_Entity_Name (Name (Nod))
                  then
                     Subp := Entity (Name (Nod));
                  end if;

                  if Present (Subp)
                    and then Is_Subprogram (Subp)
                    and then Present (First_Formal (Subp))
                  then
                     Typ := Base_Type (Etype (First_Formal (Subp)));

                     if Present (Exempt)
                       and then ((Is_Optional_Wrapper (Typ)
                                   and then
                                     Subp = Optional_Wrapper_Adjust (Typ))
                                  or else Is_TSS (Subp, TSS_Deep_Adjust))
                       and then Is_Entity_Name (First_Actual (Nod))
                       and then Contains (Exempt, Entity (First_Actual (Nod)))
                     then
                        null;

                     elsif No_Rel
                       and then Is_Access_Type (Typ)
                       and then Is_Optional_Wrapper_Access (Typ)
                       and then Subp = Optional_Wrapper_Release (Typ)
                     then
                        null;

                     else
                        Count := Count + 1;
                     end if;
                  else
                     Count := Count + 1;
                  end if;
               end;
            end if;

            case Nkind (Nod) is

               --  Actions held in semantic fields, which are not traversed

               when N_If_Expression =>
                  Scan_List (Then_Actions (Nod));
                  Scan_List (Else_Actions (Nod));

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  Scan_List (Condition_Actions (Nod));

               --  Not executed where it is

               when N_Generic_Package_Declaration
                  | N_Generic_Subprogram_Declaration
                  | N_Protected_Body
                  | N_Task_Body
               =>
                  return Skip;

               --  The finalizer of a block or body is executed at its end:
               --  inside the window if the block is inside the root,
               --  otherwise after the window (the finalizer of the block
               --  that contains the window may be put at the end of its
               --  statements).

               when N_Subprogram_Body =>
                  if Is_Finalizer (Unique_Defining_Entity (Nod)) then
                     declare
                        P : Node_Id := Parent (Nod);
                     begin
                        while Present (P)
                          and then Nkind (P) not in N_Block_Statement
                                                  | N_Entry_Body
                                                  | N_Package_Body
                                                  | N_Subprogram_Body
                                                  | N_Task_Body
                        loop
                           P := Parent (P);
                        end loop;

                        --  P is the block or body finalized: is it in the
                        --  root?

                        while Present (P) and then P /= Root loop
                           P := Parent (P);
                        end loop;

                        if No (P) then
                           return Skip;
                        end if;
                     end;
                  end if;

               when others =>
                  null;
            end case;

            if Count >= 2 then
               return Abandon;
            else
               return OK;
            end if;
         end Visit;

         --  Local variables

         Cached : Int;
         Elmt   : Elmt_Id;
         Pos    : Nat := 0;
         R      : Node_Id;
         Total  : Nat := 0;

      --  Start of processing for Calls_In

      begin
         Elmt := First_Elmt (W);
         while Present (Elmt) and then Total < 2 loop
            R   := Node (Elmt);
            Pos := Pos + 1;

            if Pos < From then
               goto Continue;
            end if;

            exit when Pos > To;

            --  After the adjustment of the only object that holds a
            --  reference (a statement of the window), the object owns its
            --  own copies: what follows uses no reference derived from the
            --  start of the window

            exit when Present (Exempt)
              and then Nkind (R) = N_Procedure_Call_Statement
              and then Is_Entity_Name (Name (R))
              and then Present (First_Actual (R))
              and then Is_Entity_Name (First_Actual (R))
              and then Contains (Exempt, Entity (First_Actual (R)))
              and then (Is_TSS (Entity (Name (R)), TSS_Deep_Adjust)
                         or else
                           (Present (First_Formal (Entity (Name (R))))
                             and then Is_Optional_Wrapper
                                        (Base_Type
                                          (Etype
                                            (First_Formal
                                              (Entity (Name (R))))))
                             and then Entity (Name (R)) =
                                        Optional_Wrapper_Adjust
                                          (Base_Type
                                            (Etype
                                              (First_Formal
                                                (Entity (Name (R))))))));

            --  A body that is a root of the window is not executed where it
            --  is declared (the calls of a subprogram declared there are
            --  counted where they are made). This includes the finalizer of
            --  the block or body that contains the window, which runs after
            --  the window (the other finalizers, of the blocks inside the
            --  roots, are counted).

            if Nkind (R) not in N_Generic_Package_Declaration
                              | N_Generic_Subprogram_Declaration
                              | N_Protected_Body
                              | N_Subprogram_Body
                              | N_Task_Body
            then
               Cached := (if Present (Exempt) or else No_Rel then -1
                          else Call_Counts.Get (R));

               if Cached >= 0 then
                  Count := Cached;
               else
                  Count := 0;
                  Root  := R;
                  Scan (R);

                  if No (Exempt) and then not No_Rel then
                     Call_Counts.Set (R, Count);
                  end if;
               end if;

               Total := Total + Count;
            end if;

            <<Continue>>
            Next_Elmt (Elmt);
         end loop;

         return Nat'Min (Total, 2);
      end Calls_In;

      -------------------
      -- Exempt_Adjust --
      -------------------

      function Exempt_Adjust (Start : Node_Id) return Elist_Id is
         Set : constant Elist_Id := Carrier_Sets.Get (Start);
      begin
         if Present (Set)
           and then List_Length (Set) = 1
           and then Present (Etype (Node (First_Elmt (Set))))
           and then (Is_Optional_Wrapper
                       (Base_Type (Etype (Node (First_Elmt (Set)))))
                      or else Has_Optional_Component
                                (Base_Type (Etype (Node (First_Elmt (Set))))))
         then
            return Set;
         else
            return No_Elist;
         end if;
      end Exempt_Adjust;

      --------------
      -- Classify --
      --------------

      procedure Classify (D : Node_Id) is
         Info      : constant Deref_Info := Deref_States.Get (D);
         P         : constant Node_Id    := Prefix (D);
         Pin       : Node_Id := Empty;
         Own_Pin   : Node_Id := Empty;
         Res       : Lifetime_Result := (True, Empty);
         Slot      : Entity_Id;
         Reason    : Int := 0;
         Unpin_Pos : Nat;
         V         : Verdict;
         W         : Elist_Id;

         function Unpinned_In_Scope (Decl : Node_Id) return Boolean;
         --  True if the pin of Slot, taken after Decl, may be removed by a
         --  statement of the scope of Decl (otherwise it is removed by the
         --  cleanup of the scope only)

         -----------------------
         -- Unpinned_In_Scope --
         -----------------------

         function Unpinned_In_Scope (Decl : Node_Id) return Boolean is
            F : constant Elist_Id := Following (Decl);
         begin
            return Unpinned_In (F, 1, Slot) /= 0;
         end Unpinned_In_Scope;

      begin
         --  The address of a block computed for the pin table, or the block
         --  being initialized by an implicit allocation (P := new T; P.all
         --  := V;), owned by no object yet: not a reference into the value
         --  of an optional object.

         if (Nkind (Parent (D)) = N_Attribute_Reference
              and then Attribute_Name (Parent (D)) = Name_Address
              and then Prefix (Parent (D)) = D)
           or else
             (Is_Entity_Name (P)
               and then Ekind (Entity (P)) in E_Constant | E_Variable
               and then not Comes_From_Source (Entity (P))
               and then Nkind (Parent (Entity (P))) = N_Object_Declaration
               and then Present (Expression (Parent (Entity (P))))
               and then Nkind (Expression (Parent (Entity (P)))) =
                          N_Allocator)
         then
            V := V_Not_A_Reference;

         elsif In_Support_Body (D) then
            V := V_Support;

         --  A dereference reached more than once (a subtree shared by two
         --  constructs), or through a construct that is not its parent:
         --  its context is unknown, so only a pin taken before both
         --  constructs and kept until the end of the scope covers it

         elsif In_Shared_Subtree (D) then
            Slot := Hoisted_Slot (D, Pin);

            if No (Slot) then
               V := V_Rejected;
               Reason := 7;

            elsif not Pin_Of_Fresh_Pointer (D) or else Unpinned_In_Scope (Pin)
            then
               V := V_Rejected;
               Reason := 8;

            else
               Res := Facts_Before_Pin_OK (Pin, Pin, Pointer_Of (D));

               if Res.OK then
                  V := V_Pinned;
               else
                  V := V_Rejected;
                  Reason := 9;
               end if;
            end if;

         else
            --  The shape of the pin is checked (not the record made by the
            --  expander)

            Slot := Verified_Slot (D);

            if Present (Slot) then
               Pin := Pin_Call_Of (D);
            else
               Slot := Hoisted_Slot (D, Pin);
            end if;

            Own_Pin := Pin;

            --  The earliest pin of the same pointer that is evaluated
            --  whenever D is and is not removed before D: when D is
            --  evaluated, its block is the one pinned there, which can be
            --  neither released nor replaced in between

            if Present (Slot) then
               declare
                  Ptr  : constant Node_Id   := Pointer_Of (D);
                  Root : constant Entity_Id := Pointer_Root (Ptr);
                  Same : Elist_Id := No_Elist;
                  Elmt : Elmt_Id;
                  P1   : Node_Id;
                  S1   : Entity_Id;
                  D1   : Node_Id;
               begin
                  if Present (Root) then
                     Same := Root_Pins.Get (Root);
                  end if;

                  if Present (Same) then
                     Elmt := First_Elmt (Same);
                     while Present (Elmt) loop
                        P1 := Node (Elmt);
                        Next_Elmt (Elmt);
                        S1 := Node (Elmt);
                        Next_Elmt (Elmt);
                        D1 := Node (Elmt);

                        if P1 /= Pin
                          and then not In_Shared_Subtree (D1)
                          and then Same_Pointer (Pointer_Of (D1), Ptr)
                          and then Dominates (P1, D)
                          and then Before (P1, Pin)
                          and then not Unpinned_Between (S1, P1, D)
                        then
                           Pin := P1;
                        end if;

                        Next_Elmt (Elmt);
                     end loop;
                  end if;
               end;
            end if;

            --  A pinned dereference: its pin must be taken on the pointer
            --  read where it is taken, before its facts, and must not be
            --  removed before the end of its window (the extension of its
            --  window is the code that runs after the construct that
            --  contains it).

            if Present (Slot) then
               declare
                  Ends   : constant Elist_Id := New_Elmt_List;
                  Exempt : constant Elist_Id := New_Elmt_List;
                  Extra  : constant Elist_Id := New_Elmt_List;
                  Known  : Boolean := True;
                  Elmt   : Elmt_Id;
               begin
                  Reference_Ends (D, Ends, Exempt, Extra, 0, Known);

                  if not Known then
                     V := V_Rejected;
                     Reason := 1;

                  elsif not Pin_Of_Fresh_Pointer (D) then
                     V := V_Rejected;
                     Reason := 5;

                  --  The pin must be held from the pin to every end of the
                  --  reference (a later unpin, or the removal of a previous
                  --  pin of the slot by the pin itself, does not matter)

                  else
                     V := V_Pinned;
                     Elmt := First_Elmt (Ends);
                     while Present (Elmt) loop
                        if Unpinned_Between (Slot, Own_Pin, Node (Elmt)) then
                           V := V_Rejected;
                           Reason := 2;
                           exit;
                        end if;

                        Next_Elmt (Elmt);
                     end loop;
                  end if;
               end;

               if V = V_Pinned then
                  Res := Facts_Before_Pin_OK (D, Pin, Pointer_Of (D));

                  if not Res.OK then
                     V := V_Rejected;
                     Reason := 9;
                  end if;
               end if;

               --  A pin does not prevent the change of a discriminant on
               --  which the name depends: no call may come between its
               --  checks and the end of the reference

               if V = V_Pinned and then Mutable_Dependent (D) then
                  Res := Mutable_Facts_OK (D, Pointer_Of (D));

                  if not Res.OK then
                     V := V_Rejected;
                     Reason := 10;
                  end if;
               end if;

            --  Not pinned: whatever the expander recorded, the verifier
            --  judges the lifetime of the reference itself. A recorded
            --  elision only names the verdict.

            else
               Res := Lifetime_OK (D);

               if Res.OK then
                  case Info.State is
                     when Elided_E1         => V := V_E1;
                     when Elided_E2         => V := V_E2;
                     when Elided_Copy_In    => V := V_Copy_In;
                     when Elided_E5         => V := V_E5;
                     when Elided_Null_Check => V := V_Null_Check;
                     when Elided_Facts      => V := V_Facts;
                     when others            => V := V_No_Region_Needed;
                  end case;

               --  The block is owned by a function result or a temporary
               --  that no user code can name (judged on the final tree)

               elsif Is_Fresh_Root (D) then
                  V := V_Fresh;

               else
                  V := V_Rejected;
                  Reason := 4;
               end if;
            end if;
         end if;

         if V = V_Rejected
           and then (Suppressed_At (D) or else Info.State = Suppressed)
         then
            V := V_Suppressed;
         end if;

         Counts (V) := Counts (V) + 1;

         if V = V_Rejected then
            Append_New_Elmt (D, Rejected);
            Append_New_Elmt (Make_Integer_Literal (Sloc (D), Reason), Reasons);
            Append_New_Elmt
              ((if Present (Res.Call) then Res.Call else D), Reject_Calls);
            Append_New_Elmt
              ((if Present (Res.Call) and then Present (Last_Fact)
                then Last_Fact else D),
               Reject_Facts);
            Error_Msg
              ("optional object used in a construct where interference "
               & "cannot be checked (not yet supported)", Sloc (D));

            if Reason = 10 then
               if Present (Res.Call) then
                  Error_Msg_Sloc := Sloc (Res.Call);
                  Error_Msg
                    ("\code called # may change a discriminant on which "
                     & "the component depends while the reference is in "
                     & "use", Sloc (D));
               end if;

               Error_Msg
                 ("\possible fix: evaluate the call into a constant "
                  & "declared before the statement", Sloc (D));

            elsif Present (Res.Call) then
               Error_Msg_Sloc := Sloc (Res.Call);
               Error_Msg
                 ("\code called # may release or replace the object "
                  & "while the reference is in use", Sloc (D));
               Error_Msg
                 ("\possible fix: copy the value into a constant declared "
                  & "before the statement", Sloc (D));
            else
               if Reason = 7 then
                  Error_Msg
                    ("\the reference is shared by two constructs made by "
                     & "the compiler", Sloc (D));
               end if;

               Error_Msg
                 ("\possible fix: copy the value of the optional object "
                  & "into a constant declared before the statement, or "
                  & "split the expression into statements", Sloc (D));
            end if;
         end if;
      end Classify;

      ----------------------
      -- Declared_Carrier --
      ----------------------

      function Declared_Carrier (M : Node_Id) return Entity_Id is
         E : Entity_Id;

         function May_Carry (Obj : Entity_Id) return Boolean;
         --  True if object Obj may hold a reference: of an access type, or,
         --  if made by the compiler, of an elementary type (a fact, see
         --  Is_Fact_Value) or of a composite type with an optional part
         --  (its bitwise copy designates the blocks of the source until it
         --  is adjusted) or with a part of an access type. Otherwise its
         --  value is a copy of data.

         ---------------
         -- May_Carry --
         ---------------

         function May_Carry (Obj : Entity_Id) return Boolean is
            T : constant Entity_Id := Etype (Obj);
         begin
            if No (T) then
               return True;
            elsif Is_Access_Type (T) then
               return True;
            elsif Comes_From_Source (Obj) then
               return False;
            elsif Is_Elementary_Type (T) then
               return True;
            elsif Is_Optional_Wrapper (Base_Type (T))
              or else Has_Optional_Component (Base_Type (T))
            then
               return True;
            else
               return Has_Access_Values (T);
            end if;
         end May_Carry;

      begin
         case Nkind (M) is
            when N_Object_Renaming_Declaration =>
               return Defining_Identifier (M);

            when N_Object_Declaration =>
               E := Defining_Identifier (M);

               if May_Carry (E) then
                  return E;
               end if;

            when N_Assignment_Statement =>
               if Is_Entity_Name (Name (M))
                 and then Present (Entity (Name (M)))
                 and then Ekind (Entity (Name (M))) in E_Constant
                                                     | E_Variable
                 and then May_Carry (Entity (Name (M)))
               then
                  return Entity (Name (M));
               end if;

            when others =>
               null;
         end case;

         return Empty;
      end Declared_Carrier;

      ---------------------------
      -- Contains_Block_Access --
      ---------------------------

      function Contains_Block_Access (M : Node_Id) return Boolean is
         Found : Boolean := False;

         procedure Scan_List (L : List_Id);
         --  Process the nodes of L

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for a dereference

         procedure Search is new Traverse_Proc (Visit);

         ---------------
         -- Scan_List --
         ---------------

         procedure Scan_List (L : List_Id) is
            Nod : Node_Id;
         begin
            if Present (L) then
               Nod := First (L);
               while Present (Nod) and then not Found loop
                  Search (Nod);
                  Next (Nod);
               end loop;
            end if;
         end Scan_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Nkind (Nod) = N_Explicit_Dereference
              and then Present (Etype (Prefix (Nod)))
              and then Is_Access_Type (Etype (Prefix (Nod)))
              and then Is_Optional_Wrapper_Access
                         (Base_Type (Etype (Prefix (Nod))))
              and then not (Nkind (Parent (Nod)) = N_Attribute_Reference
                             and then Attribute_Name (Parent (Nod)) =
                                        Name_Address)
            then
               Found := True;
               return Abandon;
            end if;

            case Nkind (Nod) is
               when N_If_Expression =>
                  Scan_List (Then_Actions (Nod));
                  Scan_List (Else_Actions (Nod));

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  Scan_List (Condition_Actions (Nod));

               when others =>
                  null;
            end case;

            return (if Found then Abandon else OK);
         end Visit;

      begin
         Search (M);
         return Found;
      end Contains_Block_Access;

      -------------------
      -- Is_Fact_Value --
      -------------------

      function Is_Fact_Value (B : Node_Id) return Boolean is
         Found : Boolean := False;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for a bound, a length or a discriminant

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if (Nkind (Nod) = N_Attribute_Reference
                 and then Get_Attribute_Id (Attribute_Name (Nod)) in
                            Attribute_First
                          | Attribute_Last
                          | Attribute_Length
                          | Attribute_Range_Length)
              or else (Nkind (Nod) = N_Selected_Component
                        and then Present (Entity (Selector_Name (Nod)))
                        and then Ekind (Entity (Selector_Name (Nod))) =
                                   E_Discriminant)
            then
               Found := True;
               return Abandon;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

      begin
         if Nkind (B) in N_Assignment_Statement | N_Object_Declaration then
            if Present (Expression (B)) then
               Search (Expression (B));
            end if;

            return Found;
         end if;

         return True;
      end Is_Fact_Value;

      ------------------
      -- Has_Fact_Use --
      ------------------

      function Has_Fact_Use (E : Entity_Id; L : Elist_Id) return Boolean is
         Found : Boolean := False;
         Root  : Node_Id;

         function Is_Fact_Reference (Ref : Node_Id) return Boolean;
         --  True if reference Ref to E (in Root) is a use as a fact

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Process one node

         procedure Scan_List (L : List_Id);
         --  Process the nodes of list L

         procedure Scan is new Traverse_Proc (Visit);

         -----------------------
         -- Is_Fact_Reference --
         -----------------------

         function Is_Fact_Reference (Ref : Node_Id) return Boolean is
            Child : Node_Id := Ref;
            Par   : Node_Id;
         begin
            while Child /= Root loop
               Par := Parent (Child);
               exit when No (Par);

               case Nkind (Par) is
                  when N_Loop_Parameter_Specification =>
                     if Child = Discrete_Subtype_Definition (Par) then
                        return False;
                     end if;

                  when N_Raise_xxx_Error =>
                     return Child = Condition (Par);

                  when N_Full_Type_Declaration
                     | N_Index_Or_Discriminant_Constraint
                     | N_Range_Constraint
                     | N_Slice
                     | N_Subtype_Declaration
                     | N_Subtype_Indication
                  =>
                     return True;

                  when N_Indexed_Component =>
                     if Child /= Prefix (Par) then
                        return True;
                     end if;

                  when N_Range =>
                     if Nkind (Parent (Par)) /= N_Loop_Parameter_Specification
                     then
                        return True;
                     end if;

                  when others =>
                     null;
               end case;

               Child := Par;
            end loop;

            return False;
         end Is_Fact_Reference;

         ---------------
         -- Scan_List --
         ---------------

         procedure Scan_List (L : List_Id) is
            Nod : Node_Id;
         begin
            if Present (L) then
               Nod := First (L);
               while Present (Nod) and then not Found loop
                  Scan (Nod);
                  Next (Nod);
               end loop;
            end if;
         end Scan_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Found then
               return Abandon;

            elsif Is_Entity_Name (Nod)
              and then Entity (Nod) = E
              and then Is_Fact_Reference (Nod)
            then
               Found := True;
               return Abandon;
            end if;

            case Nkind (Nod) is
               when N_If_Expression =>
                  Scan_List (Then_Actions (Nod));
                  Scan_List (Else_Actions (Nod));

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  Scan_List (Condition_Actions (Nod));

               when others =>
                  null;
            end case;

            return OK;
         end Visit;

         Elmt : Elmt_Id;

      --  Start of processing for Has_Fact_Use

      begin
         Elmt := First_Elmt (L);
         while Present (Elmt) and then not Found loop
            Root := Node (Elmt);
            Scan (Root);
            Next_Elmt (Elmt);
         end loop;

         return Found;
      end Has_Fact_Use;

      ------------------------
      -- Judge_Inline_Check --
      ------------------------

      procedure Judge_Inline_Check (D : Node_Id) is
         Carriers : constant Elist_Id := New_Elmt_List;
         Call     : Node_Id := Empty;
         First_C  : Node_Id := Empty;
         Decl     : Node_Id := Empty;
         T        : Node_Id := D;

         procedure Scan_List (L : List_Id);
         --  Scan the members of L in order

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Record the first call that may execute user code; reject a use
         --  of a carrier after such a call; add to Carriers the objects
         --  declared from a carrier

         procedure Scan is new Traverse_Proc (Visit);

         ---------------
         -- Scan_List --
         ---------------

         procedure Scan_List (L : List_Id) is
            M : Node_Id;
         begin
            if Present (L) then
               M := First (L);
               while Present (M) and then No (Call) loop
                  Scan (M);
                  Next (M);
               end loop;
            end if;
         end Scan_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Present (Call) then
               return Abandon;

            --  (the bodies of the finalizers and other subprograms made by
            --  the compiler: not executed here)

            elsif Nkind (Nod) in N_Package_Body
                               | N_Package_Declaration
                               | N_Protected_Body
                               | N_Subprogram_Body
                               | N_Subprogram_Declaration
                               | N_Task_Body
            then
               return Skip;

            elsif Is_Entity_Name (Nod)
              and then Present (Entity (Nod))
              and then Contains (Carriers, Entity (Nod))
            then
               if Present (First_C) then
                  Call := First_C;
                  return Abandon;
               end if;

            --  (a renaming, or an access value, made from a part of a
            --  carrier: the copy of a value, or the result of a function
            --  call, holds no reference to it)

            elsif Nod /= Decl
              and then
                (Nkind (Nod) = N_Object_Renaming_Declaration
                  or else
                    (Nkind (Nod) = N_Object_Declaration
                      and then Present (Expression (Nod))
                      and then Present (Etype (Defining_Identifier (Nod)))
                      and then Is_Access_Type
                                 (Etype (Defining_Identifier (Nod)))
                      and then not Is_Optional_Wrapper_Access
                                     (Base_Type
                                        (Etype (Defining_Identifier (Nod))))))
            then
               declare
                  X : Node_Id :=
                    (if Nkind (Nod) = N_Object_Renaming_Declaration
                     then Name (Nod) else Expression (Nod));
               begin
                  loop
                     case Nkind (X) is
                        when N_Reference
                           | N_Explicit_Dereference
                           | N_Indexed_Component
                           | N_Selected_Component
                           | N_Slice
                           | N_Attribute_Reference
                        =>
                           X := Prefix (X);

                        when N_Qualified_Expression
                           | N_Type_Conversion
                           | N_Unchecked_Type_Conversion
                        =>
                           X := Expression (X);

                        when others =>
                           exit;
                     end case;
                  end loop;

                  if Is_Entity_Name (X)
                    and then Present (Entity (X))
                    and then Contains (Carriers, Entity (X))
                  then
                     Append_Unique_Elmt (Defining_Identifier (Nod), Carriers);
                  end if;
               end;

            --  A call: its actuals are evaluated before its code runs

            elsif No (First_C) and then Is_User_Code_Node (Nod) then
               if Nkind (Nod) in N_Entry_Call_Statement
                               | N_Function_Call
                               | N_Procedure_Call_Statement
               then
                  Scan_List (Parameter_Associations (Nod));

                  if Present (Call) then
                     return Abandon;
                  end if;

                  First_C := Nod;
                  return Skip;
               end if;

               First_C := Nod;
            end if;

            case Nkind (Nod) is
               when N_And_Then
                  | N_Or_Else
               =>
                  Scan_List (Actions (Nod));

               when N_If_Expression =>
                  Scan_List (Then_Actions (Nod));
                  Scan_List (Else_Actions (Nod));

               when N_Case_Expression_Alternative =>
                  Scan_List (Actions (Nod));

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  Scan_List (Condition_Actions (Nod));

               when others =>
                  null;
            end case;

            return (if Present (Call) then Abandon else OK);
         end Visit;

         M   : Node_Id;
         Par : Node_Id;

      begin
         --  The name of which D is a prefix (not through a dereference of an
         --  optional object, whose pointer is read where the check is made)

         loop
            Par := Parent (T);
            exit when No (Par);

            if (Nkind (Par) in N_Indexed_Component | N_Slice
                 and then Prefix (Par) = T)
              or else
                (Nkind (Par) = N_Selected_Component
                  and then Prefix (Par) = T
                  and then Chars (Selector_Name (Par)) /=
                             Wrapper_Component_Name)
              or else
                (Nkind (Par) in N_Qualified_Expression
                              | N_Type_Conversion
                              | N_Unchecked_Type_Conversion
                  and then Expression (Par) = T)
            then
               T := Par;
            else
               exit;
            end if;
         end loop;

         Par := Parent (T);

         if No (Par) then
            return;

         elsif Nkind (Par) = N_Object_Renaming_Declaration
           and then Name (Par) = T
         then
            Decl := Par;

         elsif Nkind (Par) = N_Reference
           and then Is_Inline_Discriminant_Check (Parent (Par))
         then
            --  (the prefix of the inline check of an enclosing component,
            --  judged with it)

            return;

         elsif (Nkind (Par) = N_Reference
                 or else (Nkind (Par) = N_Attribute_Reference
                           and then Attribute_Name (Par) in
                                      Name_Access
                                    | Name_Unchecked_Access
                                    | Name_Unrestricted_Access))
           and then Prefix (Par) = T
         then
            if Nkind (Parent (Par)) = N_Object_Declaration
              and then Expression (Parent (Par)) = Par
            then
               Decl := Parent (Par);
            else
               Call := D;
            end if;

         else
            return;
         end if;

         --  The uses of the reference (and of the objects declared from it)
         --  after a call that may execute user code, in the order of the
         --  code that follows the capture: the members of its list, then
         --  the statements of a block whose declarations hold it, or the
         --  expression of an expression with actions whose actions hold it

         if Present (Decl) and then No (Call) then
            if not Is_List_Member (Decl) then
               Call := D;
            else
               Append_Elmt (Defining_Identifier (Decl), Carriers);
               M := Next (Decl);
               while Present (M) and then No (Call) loop
                  Scan (M);
                  Next (M);
               end loop;

               Par := Parent (Decl);

               if No (Call)
                 and then Nkind (Par) in N_Block_Statement
                                       | N_Entry_Body
                                       | N_Subprogram_Body
                                       | N_Task_Body
                 and then List_Containing (Decl) = Declarations (Par)
                 and then Present (Handled_Statement_Sequence (Par))
               then
                  Scan_List
                    (Statements (Handled_Statement_Sequence (Par)));

               elsif No (Call)
                 and then Nkind (Par) = N_Expression_With_Actions
               then
                  Scan (Expression (Par));
               end if;
            end if;
         end if;

         if Present (Call) then
            Inline_Check_Rejections := Inline_Check_Rejections + 1;
            Error_Msg
              ("component depending on a discriminant of a mutable object, "
               & "with optional parts, used where interference cannot be "
               & "checked (not yet supported)", Sloc (D));
            Error_Msg_Sloc := Sloc (Call);
            Error_Msg
              ("\code called # could change the discriminant while the "
               & "reference to the component is in use", Sloc (D));
            Error_Msg
              ("\possible fix: copy the component into a constant declared "
               & "before the statement", Sloc (D));
         end if;
      end Judge_Inline_Check;

      ---------------------
      -- In_Support_Body --
      ---------------------

      function In_Support_Body (D : Node_Id) return Boolean is
         P    : Node_Id := Parent (D);
         Subp : Entity_Id;
         Typ  : Entity_Id;

      begin
         while Present (P) loop
            if Nkind (P) = N_Subprogram_Body then
               Subp := Unique_Defining_Entity (P);

               if Is_Subprogram (Subp) and then Present (First_Formal (Subp))
               then
                  Typ := Base_Type (Etype (First_Formal (Subp)));

                  if Is_Optional_Wrapper (Typ)
                    and then Subp in Optional_Wrapper_Adjust (Typ)
                                   | Optional_Wrapper_Equality (Typ)
                                   | Optional_Wrapper_Finalize (Typ)
                                   | Optional_Wrapper_Move (Typ)
                  then
                     return True;

                  elsif Is_Access_Type (Typ)
                    and then Is_Optional_Wrapper_Access (Typ)
                    and then Subp = Optional_Wrapper_Release (Typ)
                  then
                     return True;
                  end if;
               end if;
            end if;

            P := Parent (P);
         end loop;

         return False;
      end In_Support_Body;

      -----------------
      -- Is_Boundary --
      -----------------

      function Is_Boundary (N : Node_Id) return Boolean is
         Par : constant Node_Id := Parent (N);
      begin
         if (Nkind (N) in N_Subexpr
              and then Nkind (N) not in N_Procedure_Call_Statement
                                      | N_Raise_xxx_Error)
           or else Nkind (N) in N_Case_Expression_Alternative
                              | N_Component_Association
                              | N_Discriminant_Association
                              | N_Iterated_Component_Association
                              | N_Iterated_Element_Association
                              | N_Parameter_Association
                              | N_Pragma_Argument_Association
                              | N_Subtype_Indication
           or else No (Par)
           or else Nkind (Par) in N_Subexpr | N_Case_Expression_Alternative
         then
            return False;

         elsif Nkind (Par) in N_Elsif_Part | N_Iteration_Scheme
           and then List_Containing (N) = Condition_Actions (Par)
         then
            return False;
         end if;

         return True;
      end Is_Boundary;

      -----------------
      -- Pinned_Slot --
      -----------------

      function Pinned_Slot (D : Node_Id) return Entity_Id is
         Pin  : Node_Id;
         Slot : constant Entity_Id := Verified_Slot (D);
      begin
         if Present (Slot) then
            return Slot;
         else
            return Hoisted_Slot (D, Pin);
         end if;
      end Pinned_Slot;

      --------------------------
      -- Pin_Of_Fresh_Pointer --
      --------------------------

      function Pin_Of_Fresh_Pointer (D : Node_Id) return Boolean is
         P    : constant Node_Id := Prefix (D);
         Decl : Node_Id;
         Tmp  : Entity_Id;
         Expr : Node_Id;

         function Strip (E : Node_Id) return Node_Id;
         --  E without qualifications and conversions

         function Is_Fresh_Pointer (E : Node_Id) return Boolean;
         --  True if E reads the pointer from an optional object, possibly
         --  through the pin of another region (see Pin_Dereference)

         ----------------------
         -- Is_Fresh_Pointer --
         ----------------------

         function Is_Fresh_Pointer (E : Node_Id) return Boolean is
            T : Entity_Id;
         begin
            if Nkind (E) = N_Selected_Component then
               return Chars (Selector_Name (E)) = Wrapper_Component_Name;

            elsif Nkind (E) = N_Expression_With_Actions
              and then Is_Entity_Name (Expression (E))
            then
               T := Entity (Expression (E));

               return Nkind (Parent (T)) = N_Object_Declaration
                 and then Is_List_Member (Parent (T))
                 and then List_Containing (Parent (T)) = Actions (E)
                 and then Present (Expression (Parent (T)))
                 and then Is_Fresh_Pointer
                            (Strip (Expression (Parent (T))));
            end if;

            return False;
         end Is_Fresh_Pointer;

         -----------
         -- Strip --
         -----------

         function Strip (E : Node_Id) return Node_Id is
            R : Node_Id := E;
         begin
            while Nkind (R) in N_Qualified_Expression
                             | N_Type_Conversion
                             | N_Unchecked_Type_Conversion
            loop
               R := Expression (R);
            end loop;

            return R;
         end Strip;

      begin
         if Nkind (P) = N_Expression_With_Actions then
            Tmp := Entity (Expression (P));
         elsif Is_Entity_Name (P) then
            Tmp := Entity (P);
         else
            return False;
         end if;

         Decl := Parent (Tmp);

         if Nkind (Decl) /= N_Object_Declaration
           or else No (Expression (Decl))
         then
            return False;
         end if;

         Expr := Strip (Expression (Decl));

         if Is_Fresh_Pointer (Expr) then
            return True;
         end if;

         --  The pointer captured in a constant (by the removal of side
         --  effects): the pin of its block in Slot must be taken before any
         --  call that may execute user code after the capture (the shared
         --  slot keeps that block pinned for the dereferences that follow).
         --  Or in a constant copied from such a constant (the capture of the
         --  outer name of a discriminant check, for example): Cap is then
         --  the first capture.

         for J in 1 .. 4 loop
            exit when not
              (Is_Entity_Name (Expr)
                and then Present (Entity (Expr))
                and then Ekind (Entity (Expr)) = E_Constant
                and then not Comes_From_Source (Entity (Expr))
                and then Nkind (Parent (Entity (Expr))) =
                           N_Object_Declaration
                and then Is_List_Member (Parent (Entity (Expr)))
                and then Present (Expression (Parent (Entity (Expr))))
                and then Is_Access_Type (Etype (Entity (Expr)))
                and then not Is_Fresh_Pointer
                               (Strip (Expression (Parent (Entity (Expr))))));
            Expr := Strip (Expression (Parent (Entity (Expr))));
         end loop;

         if Is_Entity_Name (Expr)
           and then Present (Entity (Expr))
           and then Ekind (Entity (Expr)) = E_Constant
           and then not Comes_From_Source (Entity (Expr))
           and then Nkind (Parent (Entity (Expr))) = N_Object_Declaration
           and then Is_List_Member (Parent (Entity (Expr)))
           and then Present (Expression (Parent (Entity (Expr))))
           and then Is_Fresh_Pointer
                      (Strip (Expression (Parent (Entity (Expr)))))
         then
            declare
               Cap  : constant Node_Id := Parent (Entity (Expr));
               W    : constant Elist_Id := Window (Cap);
               Elmt : Elmt_Id;
               Pos  : Nat := 0;
               Slot : constant Entity_Id := Pinned_Slot (D);

               function Pins_Slot (R : Node_Id) return Boolean;
               --  True if R contains the assignment of a value to Slot

               ---------------
               -- Pins_Slot --
               ---------------

               function Pins_Slot (R : Node_Id) return Boolean is
                  Found : Boolean := False;

                  function Visit (Nod : Node_Id) return Traverse_Result;
                  --  Look for Slot := <not null>

                  -----------
                  -- Visit --
                  -----------

                  function Visit (Nod : Node_Id) return Traverse_Result is
                  begin
                     if Nkind (Nod) = N_Assignment_Statement
                       and then Is_Entity_Name (Name (Nod))
                       and then Entity (Name (Nod)) = Slot
                       and then Nkind (Expression (Nod)) /= N_Null
                     then
                        Found := True;
                        return Abandon;
                     end if;

                     return OK;
                  end Visit;

                  procedure Search is new Traverse_Proc (Visit);

               begin
                  Search (R);
                  return Found;
               end Pins_Slot;

            begin
               if No (Slot) then
                  return False;
               end if;

               --  The pin in the list of the capture (both are actions of
               --  the same expression or construct): the members of the list
               --  from the capture to the pin are evaluated in order

               declare
                  M    : Node_Id := Cap;
                  Mems : constant Elist_Id := New_Elmt_List;
               begin
                  while Present (M) loop
                     Append_Elmt (M, Mems);

                     if Pins_Slot (M) then
                        return Calls_In (Mems) = 0;
                     end if;

                     Next (M);
                  end loop;

                  --  The capture in the actions of an expression with
                  --  actions and the pin in its expression (the conversion
                  --  of the value of an optional object in a dependent
                  --  expression of a conditional expression, for example):
                  --  the expression is evaluated after all the actions, so
                  --  the code between the capture and the pin is in the
                  --  actions that follow the capture and in the expression

                  if Nkind (Parent (Cap)) = N_Expression_With_Actions
                    and then List_Containing (Cap) = Actions (Parent (Cap))
                    and then Pins_Slot (Expression (Parent (Cap)))
                  then
                     Append_Elmt (Expression (Parent (Cap)), Mems);
                     return Calls_In (Mems) = 0;
                  end if;
               end;

               if No (W) then
                  return False;
               end if;

               Elmt := First_Elmt (W);
               while Present (Elmt) loop
                  Pos := Pos + 1;

                  if Pins_Slot (Node (Elmt)) then
                     return Calls_In (W, To => Pos) = 0;
                  end if;

                  Next_Elmt (Elmt);
               end loop;

               return False;
            end;
         end if;

         return False;
      end Pin_Of_Fresh_Pointer;

      --------------------
      -- Pointer_Origin --
      --------------------

      function Pointer_Origin (D : Node_Id) return Node_Id is
         P    : Node_Id := Prefix (D);
         Decl : Node_Id;

      begin
         while Nkind (P) in N_Qualified_Expression
                          | N_Type_Conversion
                          | N_Unchecked_Type_Conversion
         loop
            P := Expression (P);
         end loop;

         if Nkind (P) = N_Selected_Component
           and then Chars (Selector_Name (P)) = Wrapper_Component_Name
         then
            return D;

         elsif Is_Entity_Name (P)
           and then Present (Entity (P))
           and then Ekind (Entity (P)) in E_Constant | E_Variable
           and then not Comes_From_Source (Entity (P))
         then
            Decl := Parent (Entity (P));

            if Nkind (Decl) = N_Object_Declaration
              and then Is_List_Member (Decl)
            then
               return Decl;
            end if;
         end if;

         return Empty;
      end Pointer_Origin;

      --------------------
      -- References_Any --
      --------------------

      function References_Any (M : Node_Id; Set : Elist_Id) return Boolean is
         Found : Boolean := False;

         procedure Scan_List (L : List_Id);
         --  Scan the nodes of L

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Process one node

         procedure Scan is new Traverse_Proc (Visit);

         ---------------
         -- Scan_List --
         ---------------

         procedure Scan_List (L : List_Id) is
            Nod : Node_Id;
         begin
            if Present (L) then
               Nod := First (L);
               while Present (Nod) and then not Found loop
                  Scan (Nod);
                  Next (Nod);
               end loop;
            end if;
         end Scan_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Found then
               return Abandon;

            elsif Is_Entity_Name (Nod)
              and then Present (Entity (Nod))
              and then Contains (Set, Entity (Nod))
            then
               Found := True;
               return Abandon;
            end if;

            case Nkind (Nod) is
               when N_If_Expression =>
                  Scan_List (Then_Actions (Nod));
                  Scan_List (Else_Actions (Nod));

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  Scan_List (Condition_Actions (Nod));

               when others =>
                  null;
            end case;

            return (if Found then Abandon else OK);
         end Visit;

      --  Start of processing for References_Any

      begin
         Scan (M);
         return Found;
      end References_Any;

      -------------------------
      -- References_Any_List --
      -------------------------

      function References_Any_List
        (L   : List_Id;
         Set : Elist_Id) return Boolean
      is
         Nod : Node_Id;
      begin
         if Present (L) then
            Nod := First (L);
            while Present (Nod) loop
               if References_Any (Nod, Set) then
                  return True;
               end if;

               Next (Nod);
            end loop;
         end if;

         return False;
      end References_Any_List;

      -------------------
      -- Suppressed_At --
      -------------------

      function Suppressed_At (D : Node_Id) return Boolean is

         function Last_In (L : List_Id; Upto : Node_Id) return Int;
         --  Return the state set by the last pragma Suppress (1) or
         --  Unsuppress (0) of Interference_Check or All_Checks of list L
         --  before Upto (in the whole list if Upto is Empty or not in L), or
         --  -1 if there is none

         -------------
         -- Last_In --
         -------------

         function Last_In (L : List_Id; Upto : Node_Id) return Int is
            Arg    : Node_Id;
            Id     : Node_Id;
            Nod    : Node_Id;
            Result : Int := -1;

         begin
            if No (L) then
               return -1;
            end if;

            Nod := First (L);
            while Present (Nod) and then Nod /= Upto loop
               if Nkind (Nod) = N_Pragma
                 and then Pragma_Name (Nod) in Name_Suppress
                                             | Name_Unsuppress
                 and then Present (Pragma_Argument_Associations (Nod))
               then
                  Arg := First (Pragma_Argument_Associations (Nod));

                  if No (Next (Arg)) then
                     Id := Get_Pragma_Arg (Arg);

                     if Nkind (Id) = N_Identifier
                       and then Chars (Id) in Name_Interference_Check
                                            | Name_All_Checks
                     then
                        Result :=
                          (if Pragma_Name (Nod) = Name_Suppress then 1
                           else 0);
                     end if;
                  end if;
               end if;

               Next (Nod);
            end loop;

            return Result;
         end Last_In;

         --  Local variables

         N    : Node_Id := D;
         Par  : Node_Id;
         Spec : Node_Id;
         St   : Int;

      --  Start of processing for Suppressed_At

      begin
         loop
            Par := Parent (N);
            exit when No (Par);
            St := -1;

            case Nkind (Par) is
               when N_Block_Statement
                  | N_Entry_Body
                  | N_Package_Body
                  | N_Subprogram_Body
                  | N_Task_Body
               =>
                  St := Last_In (Declarations (Par), N);

                  --  A pragma of the specification of a package applies to
                  --  its body

                  if St < 0
                    and then Nkind (Par) = N_Package_Body
                    and then Present (Corresponding_Spec (Par))
                  then
                     Spec := Parent (Corresponding_Spec (Par));

                     if Nkind (Spec) = N_Package_Specification then
                        St := Last_In (Private_Declarations (Spec), Empty);

                        if St < 0 then
                           St := Last_In (Visible_Declarations (Spec), Empty);
                        end if;
                     end if;
                  end if;

               when N_Package_Specification =>
                  if Is_List_Member (N)
                    and then List_Containing (N) = Private_Declarations (Par)
                  then
                     St := Last_In (Private_Declarations (Par), N);

                     if St < 0 then
                        St := Last_In (Visible_Declarations (Par), Empty);
                     end if;
                  else
                     St := Last_In (Visible_Declarations (Par), N);
                  end if;

               when N_Compilation_Unit =>
                  St := Last_In (Context_Items (Par), Empty);

                  if St < 0 then
                     St :=
                       Last_In (Config_Pragmas (Aux_Decls_Node (Par)), Empty);
                  end if;

               when others =>
                  null;
            end case;

            if St >= 0 then
               return St = 1;
            end if;

            N := Par;
         end loop;

         return Suppress_Options.Suppress (Interference_Check);
      end Suppressed_At;

      -----------------------
      -- Unpins_In_Base_OK --
      -----------------------

      function Unpins_In_Base_OK
        (W    : Elist_Id;
         Base : Nat;
         Slot : Entity_Id;
         D    : Node_Id) return Boolean
      is
         All_OK : Boolean := True;

         function Is_Elementary_Call (C : Node_Id) return Boolean is
           (Nkind (C) = N_Function_Call
             and then Present (Etype (C))
             and then Is_Elementary_Type (Etype (C))
             and then not Is_Access_Type (Etype (C)));
         --  True if C is a function call with an elementary result other
         --  than an access value

         function Call_Of (Nod : Node_Id) return Node_Id;
         --  The innermost function call that has Nod in an actual, if it is
         --  an elementary call, otherwise Empty

         -------------
         -- Call_Of --
         -------------

         function Call_Of (Nod : Node_Id) return Node_Id is
            Child : Node_Id := Nod;
            Par   : Node_Id;
         begin
            loop
               Par := Parent (Child);

               if No (Par)
                 or else Nkind (Par) not in N_Subexpr
                                           | N_Parameter_Association
                 or else Nkind (Par) = N_Procedure_Call_Statement
               then
                  return Empty;

               elsif Nkind (Par) = N_Function_Call
                 and then Child /= Name (Par)
               then
                  return (if Is_Elementary_Call (Par) then Par else Empty);
               end if;

               Child := Par;
            end loop;
         end Call_Of;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Check each Slot := null

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
            P    : Node_Id;
            Decl : Node_Id;
            Call : Node_Id;
         begin
            if Nkind (Nod) = N_Subprogram_Body then
               return Skip;

            --  (Not the removal of the previous pin of the slot by D
            --  itself, in a loop: see Pin_Dereference.)

            elsif Nkind (Nod) = N_Assignment_Statement
              and then Is_Entity_Name (Name (Nod))
              and then Entity (Name (Nod)) = Slot
              and then Nkind (Expression (Nod)) = N_Null
              and then not Is_Ancestor_Node (Prefix (D), Nod)
            then
               P := Parent (Nod);
               while Present (P)
                 and then Nkind (P) /= N_Expression_With_Actions
               loop
                  P := Parent (P);
               end loop;

               All_OK := False;

               if Present (P) then
                  Decl := First (Actions (P));

                  if Nkind (Decl) = N_Object_Declaration
                    and then Present (Expression (Decl))
                  then
                     Call := Expression (Decl);

                     --  The call contains D, or (a slot shared with other
                     --  dereferences) D is in another such call, which is
                     --  disjoint from it: D's reference is then used only
                     --  during its own call, while the slot holds a pin
                     --  taken again by D (see Pin_Dereference)

                     All_OK := Is_Elementary_Call (Call)
                       and then (Is_Ancestor_Node (Call, D)
                                  or else
                                    (Present (Call_Of (D))
                                      and then not Is_Ancestor_Node
                                                     (Call, Call_Of (D))
                                      and then not Is_Ancestor_Node
                                                     (Call_Of (D), Call)));
                  end if;
               end if;

               if not All_OK then
                  return Abandon;
               end if;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

         Elmt : Elmt_Id;
         Pos  : Nat := 0;

      begin
         Elmt := First_Elmt (W);
         while Present (Elmt) and then Pos < Base and then All_OK loop
            Pos := Pos + 1;
            Search (Node (Elmt));
            Next_Elmt (Elmt);
         end loop;

         return All_OK;
      end Unpins_In_Base_OK;

      -----------------
      -- Unpinned_In --
      -----------------

      function Unpinned_In (W : Elist_Id; From : Nat; Slot : Entity_Id)
        return Nat
      is
         Found : Boolean := False;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for Slot := null

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Nkind (Nod) = N_Assignment_Statement
              and then Is_Entity_Name (Name (Nod))
              and then Entity (Name (Nod)) = Slot
              and then Nkind (Expression (Nod)) = N_Null
            then
               Found := True;
               return Abandon;

            --  A subprogram body runs when it is called: the pins of a
            --  region are removed by the code of the region (after a
            --  declaration) or by the finalizer of the block or body that
            --  contains the region, which runs at its end.

            elsif Nkind (Nod) = N_Subprogram_Body then
               return Skip;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

         Elmt : Elmt_Id;
         Pos  : Nat := 0;

      --  Start of processing for Unpinned_In

      begin
         Elmt := First_Elmt (W);
         while Present (Elmt) and then not Found loop
            Pos := Pos + 1;

            --  The finalizer of the enclosing block runs after the window

            if Pos >= From and then Nkind (Node (Elmt)) /= N_Subprogram_Body
            then
               Search (Node (Elmt));
            end if;

            Next_Elmt (Elmt);
         end loop;

         return (if Found then Pos else 0);
      end Unpinned_In;

      -----------------
      -- Verify_Tree --
      -----------------

      procedure Verify_Tree (Root : Node_Id; Counting : Boolean) is

         procedure Scan_List (L : List_Id);
         --  Process the nodes of L

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Process one node (see Visit_Node), and record its foreign
         --  children if its children are traversed

         function Visit_Node (Nod : Node_Id) return Traverse_Result;
         --  Process one node

         procedure Scan is new Traverse_Proc (Visit);

         procedure Note_Foreign_Children (Nod : Node_Id);
         --  Record the syntactic children of Nod (other than entities and
         --  members of lists) whose parent is not Nod (see Foreign_Children)

         ---------------------------
         -- Note_Foreign_Children --
         ---------------------------

         procedure Note_Foreign_Children (Nod : Node_Id) is
            function Visit_Child (C : Node_Id) return Traverse_Result;
            --  Record C if its parent is not Nod

            -----------------
            -- Visit_Child --
            -----------------

            function Visit_Child (C : Node_Id) return Traverse_Result is
            begin
               if C = Nod then
                  return OK;

               elsif Nkind (C) not in N_Entity
                 and then not Is_List_Member (C)
                 and then Parent (C) /= Nod
               then
                  Append_Elmt (C, Foreign_Children);
                  Append_Elmt (Nod, Foreign_Children);
               end if;

               return Skip;
            end Visit_Child;

            procedure Children is new Traverse_Proc (Visit_Child);

         begin
            Children (Nod);
         end Note_Foreign_Children;

         ---------------
         -- Scan_List --
         ---------------

         procedure Scan_List (L : List_Id) is
            Nod : Node_Id;
         begin
            if Present (L) then
               Nod := First (L);
               while Present (Nod) loop
                  Scan (Nod);
                  Next (Nod);
               end loop;
            end if;
         end Scan_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
            Result : constant Traverse_Result := Visit_Node (Nod);
         begin
            if Counting and then Result = OK then
               Note_Foreign_Children (Nod);
            end if;

            return Result;
         end Visit;

         ----------------
         -- Visit_Node --
         ----------------

         function Visit_Node (Nod : Node_Id) return Traverse_Result is
            Ent : Entity_Id;

         begin
            if Counting and then Nod <= Reach_Counts.Last then
               if Reach_Counts.Table (Nod) < Reach_Count'Last then
                  Reach_Counts.Table (Nod) := Reach_Counts.Table (Nod) + 1;
               end if;
            end if;

            case Nkind (Nod) is
               when N_Explicit_Dereference =>
                  if not Counting
                    and then Is_Inline_Discriminant_Check (Prefix (Nod))
                  then
                     Judge_Inline_Check (Nod);

                  elsif Present (Etype (Prefix (Nod)))
                    and then Is_Access_Type (Etype (Prefix (Nod)))
                    and then Is_Optional_Wrapper_Access
                               (Base_Type (Etype (Prefix (Nod))))
                  then
                     if not Counting then
                        Classify (Nod);

                     --  Record the pins of each slot

                     else
                        declare
                           Pin  : Node_Id;
                           Slot : Entity_Id := Verified_Slot (Nod);
                           L    : Elist_Id;
                           Root : Entity_Id;
                        begin
                           if Present (Slot) then
                              Pin := Pin_Call_Of (Nod);
                           else
                              Slot := Hoisted_Slot (Nod, Pin);
                           end if;

                           Root := Pointer_Root (Pointer_Of (Nod));

                           if Present (Slot)
                             and then Present (Pin)
                             and then Present (Root)
                           then
                              L := Root_Pins.Get (Root);

                              if No (L) then
                                 L := New_Elmt_List;
                                 Root_Pins.Set (Root, L);
                              end if;

                              if not Contains (L, Pin) then
                                 Append_Elmt (Pin, L);
                                 Append_Elmt (Slot, L);
                                 Append_Elmt (Nod, L);
                              end if;
                           end if;
                        end;
                     end if;
                  end if;

               --  Not code: generic units, default expressions (copied
               --  where they are evaluated), aspect specifications (and
               --  the pragmas that remain in the tree: those that generate
               --  code are rewritten)

               when N_Aspect_Specification
                  | N_Discriminant_Specification
                  | N_Formal_Object_Declaration
                  | N_Generic_Package_Declaration
                  | N_Generic_Subprogram_Declaration
                  | N_Parameter_Specification
                  | N_Pragma
               =>
                  return Skip;

               --  The actuals of an instantiation are evaluated in the
               --  instance (the declarations of its formal objects, which
               --  may share them)

               when N_Function_Instantiation
                  | N_Package_Instantiation
                  | N_Procedure_Instantiation
               =>
                  return Skip;

               when N_Package_Body
                  | N_Subprogram_Body
               =>
                  Ent := Unique_Defining_Entity (Nod);

                  if Present (Ent) and then Is_Generic_Unit (Ent) then
                     return Skip;
                  end if;

               --  The default expression of a component is not code

               when N_Component_Declaration =>
                  Scan (Component_Definition (Nod));
                  return Skip;

               --  Actions held in semantic fields, which are not traversed

               when N_If_Expression =>
                  Scan_List (Then_Actions (Nod));
                  Scan_List (Else_Actions (Nod));

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  Scan_List (Condition_Actions (Nod));

               when others =>
                  null;
            end case;

            return OK;
         end Visit_Node;

      --  Start of processing for Verify_Tree

      begin
         Scan (Root);
      end Verify_Tree;

      ------------
      -- Window --
      ------------

      function Window (Start : Node_Id) return Elist_Id is
         B         : Node_Id := Empty;
         Base      : Nat;
         Carr      : Entity_Id;
         Copied    : Boolean := False;
         Last_Part : Node_Id := Empty;
         Elmt   : Elmt_Id;
         Follow : Elist_Id;
         Last   : Nat;
         N      : Node_Id := Start;
         Par    : Node_Id;
         Pos    : Nat;
         Res    : Elist_Id;
         Set    : Elist_Id;

         function First_Part (M : Node_Id; Set : Elist_Id) return Node_Id;
         --  M is a statement or declaration that refers to an object of Set.
         --  If all these references are in the part of M that is evaluated
         --  before anything else in M and whose value is an elementary copy
         --  (the condition of an if statement, the selector of a case
         --  statement, the range of a for loop), return that part, otherwise
         --  Empty.

         ----------------
         -- First_Part --
         ----------------

         function First_Part (M : Node_Id; Set : Elist_Id) return Node_Id is
            Part : Node_Id := Empty;
            Rest : Boolean := False;

            function Visit (Nod : Node_Id) return Traverse_Result;
            --  Note references to Set outside Part

            -----------
            -- Visit --
            -----------

            function Visit (Nod : Node_Id) return Traverse_Result is
            begin
               if Nod = Part then
                  return Skip;

               elsif Is_Entity_Name (Nod)
                 and then Present (Entity (Nod))
                 and then Contains (Set, Entity (Nod))
               then
                  Rest := True;
                  return Abandon;

               --  Actions held in semantic fields

               elsif Nkind (Nod) = N_If_Expression
                 and then (References_Any_List (Then_Actions (Nod), Set)
                            or else
                           References_Any_List (Else_Actions (Nod), Set))
               then
                  Rest := True;
                  return Abandon;

               elsif Nkind (Nod) in N_Elsif_Part | N_Iteration_Scheme
                 and then References_Any_List (Condition_Actions (Nod), Set)
               then
                  Rest := True;
                  return Abandon;
               end if;

               return OK;
            end Visit;

            procedure Search is new Traverse_Proc (Visit);

         --  Start of processing for First_Part

         begin
            case Nkind (M) is
               when N_If_Statement =>
                  Part := Condition (M);

               when N_Case_Statement =>
                  Part := Expression (M);

               when N_Loop_Statement =>
                  if Present (Iteration_Scheme (M))
                    and then Present
                               (Loop_Parameter_Specification
                                  (Iteration_Scheme (M)))
                  then
                     Part :=
                       Discrete_Subtype_Definition
                         (Loop_Parameter_Specification
                            (Iteration_Scheme (M)));
                  end if;

               when others =>
                  null;
            end case;

            if No (Part) then
               return Empty;
            end if;

            Search (M);

            return (if Rest then Empty else Part);
         end First_Part;

      --  Start of processing for Window

      begin
         if Base_Counts.Get (Start) >= 0 then
            return Windows.Get (Start);
         end if;

         loop
            if Is_List_Member (N) and then Is_Boundary (N) then
               B := N;
               exit;

            --  The value of an allocator designates a new block, into which
            --  the value of its expression is copied: it holds no reference
            --  derived from Start.

            elsif Nkind (N) = N_Allocator then
               Copied := True;
            end if;

            Par := Parent (N);

            --  Likewise the result of a function call, a new object, unless
            --  it may designate a part of an actual (see Result_May_Refer)

            if Nkind (Par) = N_Function_Call
              and then N /= Name (Par)
              and then not Result_May_Refer (Par)
            then
               Copied := True;
            end if;

            if No (Par) then
               Base_Counts.Set (Start, 0);
               Windows.Set (Start, No_Elist);
               return No_Elist;

            elsif (Nkind (Par) in N_Elsif_Part
                                | N_Exit_Statement
                                | N_If_Statement
                                | N_Iteration_Scheme
                    and then N = Condition (Par))
              or else (Nkind (Par) = N_Case_Statement
                        and then N = Expression (Par))
              or else (Nkind (Par) = N_Loop_Parameter_Specification
                        and then N = Discrete_Subtype_Definition (Par))

              --  The condition of the access check of a value of the access
              --  type of an optional wrapper: the value read from the block
              --  is only compared with null (the dereferences of that value
              --  that rely on the check either have no call that may execute
              --  user code in their window, or check again when they pin
              --  their block, see Pin_Dereference)

              or else (Nkind (Par) = N_Raise_Constraint_Error
                        and then N = Condition (Par)
                        and then Nkind (N) = N_Op_Eq
                        and then Nkind (Right_Opnd (N)) = N_Null
                        and then Present (Etype (Left_Opnd (N)))
                        and then Is_Access_Type (Etype (Left_Opnd (N)))
                        and then Is_Optional_Wrapper_Access
                                   (Base_Type (Etype (Left_Opnd (N)))))
            then
               Res := New_Elmt_List;
               Append_Elmt (N, Res);

               if Nkind (Par) in N_Elsif_Part | N_Iteration_Scheme
                 and then Present (Condition_Actions (Par))
               then
                  declare
                     Act : Node_Id := First (Condition_Actions (Par));
                  begin
                     while Present (Act) loop
                        Append_Elmt (Act, Res);
                        Next (Act);
                     end loop;
                  end;
               end if;

               Base_Counts.Set (Start, List_Length (Res));
               Windows.Set (Start, Res);
               return Res;
            end if;

            N := Par;
         end loop;

         Res := New_Elmt_List;
         Append_Elmt (B, Res);
         Base := 1;

         Carr := (if Copied then Empty else Declared_Carrier (B));

         if Present (Carr) then

            --  A source object of a package specification that may hold a
            --  reference can be used anywhere

            if Nkind (Parent (B)) = N_Package_Specification
              and then Comes_From_Source (Carr)
            then
               Base_Counts.Set (Start, 0);
               Windows.Set (Start, No_Elist);
               return No_Elist;
            end if;

            Follow := Following (B);

            --  An object of an elementary type made by the compiler holds a
            --  reference only as a fact (see Is_Fact_Value and Has_Fact_Use),
            --  which an access to a block may rely upon: the window extends
            --  to the last statement or declaration that refers to the fact
            --  (or to a subtype or another fact declared from it) and that
            --  accesses a block (contains a dereference of a value of the
            --  access type of an optional wrapper), and includes everything
            --  in between.

            if Present (Etype (Carr))
              and then Is_Elementary_Type (Etype (Carr))
              and then not Is_Access_Type (Etype (Carr))
            then
               if Is_Fact_Value (B) and then Has_Fact_Use (Carr, Follow) then
                  Set := New_Elmt_List;
                  Append_Elmt (Carr, Set);
                  Last := 0;
                  Pos  := 0;

                  Elmt := First_Elmt (Follow);
                  while Present (Elmt) loop
                     Pos := Pos + 1;

                     if References_Any (Node (Elmt), Set) then
                        if Nkind (Node (Elmt)) in N_Full_Type_Declaration
                                                | N_Object_Declaration
                                                | N_Subtype_Declaration
                        then
                           Append_Elmt
                             (Defining_Identifier (Node (Elmt)), Set);
                        end if;

                        if Contains_Block_Access (Node (Elmt)) then
                           Last := Pos;
                        end if;
                     end if;

                     Next_Elmt (Elmt);
                  end loop;

                  Pos  := 0;
                  Elmt := First_Elmt (Follow);
                  while Present (Elmt) and then Pos < Last loop
                     Pos := Pos + 1;
                     Append_Elmt (Node (Elmt), Res);
                     Next_Elmt (Elmt);
                  end loop;
               end if;

               Base_Counts.Set (Start, Base);
               Windows.Set (Start, Res);
               return Res;
            end if;

            Set := New_Elmt_List;
            Append_Elmt (Carr, Set);
            Last := 0;
            Pos  := 0;

            Elmt := First_Elmt (Follow);
            while Present (Elmt) loop
               Pos := Pos + 1;

               if References_Any (Node (Elmt), Set) then
                  Last := Pos;
                  Last_Part := First_Part (Node (Elmt), Set);
                  Carr := Declared_Carrier (Node (Elmt));

                  if Present (Carr) and then not Contains (Set, Carr) then
                     Append_Elmt (Carr, Set);
                  end if;
               end if;

               Next_Elmt (Elmt);
            end loop;

            --  The statements and declarations up to the last one that refers
            --  to an object of Set are included whole, except the last one,
            --  if the references are only in the part that it evaluates first

            Pos  := 0;
            Elmt := First_Elmt (Follow);
            while Present (Elmt) and then Pos < Last loop
               Pos := Pos + 1;

               if Pos = Last and then Present (Last_Part) then
                  Append_Elmt (Last_Part, Res);
               else
                  Append_Elmt (Node (Elmt), Res);
               end if;

               Next_Elmt (Elmt);
            end loop;

            Carrier_Sets.Set (Start, Set);
         end if;

         Base_Counts.Set (Start, Base);
         Windows.Set (Start, Res);
         return Res;
      end Window;

      ---------------
      -- Following --
      ---------------

      function Following (B : Node_Id) return Elist_Id is
         Cur    : Node_Id := B;
         L      : List_Id;
         Nxt    : Node_Id;
         P      : Node_Id;
         Result : constant Elist_Id := New_Elmt_List;

      begin
         loop
            Nxt := Next (Cur);

            if Present (Nxt) then
               Append_Elmt (Nxt, Result);
               Cur := Nxt;

            else
               L := List_Containing (Cur);
               P := Parent (Cur);

               if Nkind (P) in N_Accept_Statement
                             | N_Block_Statement
                             | N_Entry_Body
                             | N_Package_Body
                             | N_Subprogram_Body
                             | N_Task_Body
                 and then L = Declarations (P)
               then
                  if Present (Handled_Statement_Sequence (P)) then
                     Append_Elmt (Handled_Statement_Sequence (P), Result);
                  end if;

                  exit;

               elsif Nkind (P) = N_Extended_Return_Statement
                 and then L = Return_Object_Declarations (P)
               then
                  if Present (Handled_Statement_Sequence (P)) then
                     Append_Elmt (Handled_Statement_Sequence (P), Result);
                  end if;

                  exit;

               elsif Nkind (P) = N_Package_Specification
                 and then L = Visible_Declarations (P)
                 and then not Is_Empty_List (Private_Declarations (P))
               then
                  Cur := First (Private_Declarations (P));
                  Append_Elmt (Cur, Result);

               elsif Nkind (P) in N_Compound_Statement | N_Freeze_Entity
                 and then Is_List_Member (P)
               then
                  Cur := P;

               else
                  exit;
               end if;
            end if;
         end loop;

         return Result;
      end Following;

      -------------
      -- Between --
      -------------

      function Between
        (C     : Node_Id;
         Final : Boolean;
         F     : Node_Id;
         E     : Node_Id) return Boolean
      is
         Anc : constant Elist_Id := New_Elmt_List;
         CA  : Node_Id;
         X   : Node_Id;

      begin
         if Loop_Between (E, C, F) then
            return True;

         --  The end of a block comes after what the block contains

         elsif Final and then Is_Ancestor_Node (C, E) then
            return False;
         elsif Final and then Is_Ancestor_Node (C, F) then
            return True;
         end if;

         --  The innermost construct that contains F and E

         X := F;
         while Present (X) loop
            Append_Elmt (X, Anc);
            X := Parent (X);
         end loop;

         CA := E;
         while Present (CA) and then not Contains (Anc, CA) loop
            CA := Parent (CA);
         end loop;

         if No (CA) then
            return True;
         end if;

         return Is_Ancestor_Node (CA, C)
           and then not Before (C, F)
           and then not Before (E, C);
      end Between;

      ---------------
      -- Canonical --
      ---------------

      function Canonical (N : Node_Id) return Node_Id is
         R : Node_Id := N;
         E : Entity_Id;
         D : Node_Id;

      begin
         for J in 1 .. 32 loop
            case Nkind (R) is
               when N_Qualified_Expression
                  | N_Type_Conversion
                  | N_Unchecked_Type_Conversion
               =>
                  R := Expression (R);

               when N_Expression_With_Actions =>
                  exit when not Is_Entity_Name (Expression (R));
                  R := Expression (R);

               when N_Expanded_Name
                  | N_Identifier
               =>
                  E := Entity (R);

                  exit when No (E) or else Ekind (E) not in E_Constant
                                                          | E_Variable;

                  --  A renaming: the name renamed

                  if Present (Renamed_Object (E))
                    and then Nkind (Renamed_Object (E)) in N_Subexpr
                  then
                     R := Renamed_Object (E);

                  --  An object made by the compiler to hold a pointer

                  else
                     exit when Comes_From_Source (E)
                       or else Ekind (E) /= E_Constant
                       or else No (Etype (E))
                       or else not Is_Access_Type (Etype (E))
                       or else not Is_Optional_Wrapper_Access
                                     (Base_Type (Etype (E)));

                     D := Parent (E);

                     exit when Nkind (D) /= N_Object_Declaration
                       or else No (Expression (D));

                     R := Expression (D);
                  end if;

               when others =>
                  exit;
            end case;
         end loop;

         return R;
      end Canonical;

      -------------------
      -- Collect_Calls --
      -------------------

      procedure Collect_Calls
        (Root   : Node_Id;
         Calls  : Elist_Id;
         Finals : Elist_Id)
      is
         procedure Scan_List (L : List_Id);
         --  Scan the nodes of L

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Process one node

         procedure Scan is new Traverse_Proc (Visit);

         ---------------
         -- Scan_List --
         ---------------

         procedure Scan_List (L : List_Id) is
            Nod : Node_Id;
         begin
            if Present (L) then
               Nod := First (L);
               while Present (Nod) loop
                  Scan (Nod);
                  Next (Nod);
               end loop;
            end if;
         end Scan_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
            P : Node_Id;
         begin
            if Is_User_Code_Node (Nod) then
               Append_Elmt (Nod, Calls);
            end if;

            case Nkind (Nod) is
               when N_If_Expression =>
                  Scan_List (Then_Actions (Nod));
                  Scan_List (Else_Actions (Nod));

               --  The removal of the pin taken by a pinned dereference in a
               --  previous iteration of a loop (see Pin_Dereference): the
               --  block is released there only if it was detached while
               --  pinned, which requires user code to run while the pin is
               --  held, in the loop

               when N_If_Statement =>
                  if Is_Repin_Release (Nod) then
                     return Skip;
                  end if;

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  Scan_List (Condition_Actions (Nod));

               when N_Generic_Package_Declaration
                  | N_Generic_Subprogram_Declaration
                  | N_Protected_Body
                  | N_Task_Body
               =>
                  return Skip;

               --  A finalizer runs at the end of the block or body that it
               --  finalizes; the other bodies run where they are called

               when N_Subprogram_Body =>
                  if Is_Finalizer (Unique_Defining_Entity (Nod)) then
                     declare
                        Inner_Calls  : constant Elist_Id := New_Elmt_List;
                        Inner_Finals : constant Elist_Id := New_Elmt_List;
                     begin
                        Collect_Calls
                          (Handled_Statement_Sequence (Nod),
                           Inner_Calls, Inner_Finals);

                        if not Is_Empty_Elmt_List (Inner_Calls)
                          or else not Is_Empty_Elmt_List (Inner_Finals)
                        then
                           P := Parent (Nod);
                           while Present (P)
                             and then Nkind (P) not in N_Block_Statement
                                                     | N_Entry_Body
                                                     | N_Package_Body
                                                     | N_Subprogram_Body
                                                     | N_Task_Body
                           loop
                              P := Parent (P);
                           end loop;

                           if Present (P) then
                              Append_Elmt (P, Finals);
                           end if;
                        end if;
                     end;
                  end if;

                  return Skip;

               when others =>
                  null;
            end case;

            return OK;
         end Visit;

      --  Start of processing for Collect_Calls

      begin
         Scan (Root);
      end Collect_Calls;

      ---------------
      -- Dominates --
      ---------------

      function Dominates (A, B : Node_Id) return Boolean is
         X   : Node_Id := A;
         Par : Node_Id;

      begin
         if not Before (A, B) then
            return False;
         end if;

         --  A is evaluated whenever the construct that contains A and B is:
         --  no conditional part between A and that construct

         loop
            Par := Parent (X);

            exit when No (Par);

            --  Par is the innermost construct that contains A and B: A is
            --  in a member of a list before the one that contains B

            if Is_Ancestor_Node (Par, B)
              and then Is_List_Member (X)
              and then (Nkind (X) not in N_Subexpr
                         or else Nkind (X) in N_Procedure_Call_Statement
                                            | N_Raise_xxx_Error)
              and then Nkind (X) not in N_Case_Expression_Alternative
                                      | N_Case_Statement_Alternative
                                      | N_Component_Association
                                      | N_Elsif_Part
                                      | N_Exception_Handler
                                      | N_Iterated_Component_Association
                                      | N_Parameter_Association
                                      | N_Variant
            then
               declare
                  Cb : Node_Id := B;
               begin
                  while Parent (Cb) /= Par loop
                     Cb := Parent (Cb);
                  end loop;

                  exit when Is_List_Member (Cb)
                    and then List_Containing (Cb) = List_Containing (X);
               end;
            end if;

            case Nkind (Par) is
               when N_And_Then
                  | N_Or_Else
               =>
                  if X /= Left_Opnd (Par) then
                     return False;
                  end if;

               when N_If_Expression =>
                  if X /= First (Expressions (Par)) then
                     return False;
                  end if;

               when N_Case_Expression
                  | N_Case_Statement
               =>
                  if X /= Expression (Par) then
                     return False;
                  end if;

               when N_If_Statement =>
                  if X /= Condition (Par) then
                     return False;
                  end if;

               when N_Loop_Statement =>
                  if X /= Iteration_Scheme (Par) then
                     return False;
                  end if;

               when N_Handled_Sequence_Of_Statements =>
                  if Is_List_Member (X)
                    and then List_Containing (X) /= Statements (Par)
                  then
                     return False;
                  end if;

               when N_Iterated_Component_Association
                  | N_Iterated_Element_Association
                  | N_Quantified_Expression
                  | N_Subprogram_Body
               =>
                  return False;

               when others =>
                  null;
            end case;

            --  Par is the innermost construct that contains A and B

            exit when Is_Ancestor_Node (Par, B);

            X := Par;
         end loop;

         return True;
      end Dominates;

      -------------------
      -- Earliest_Fact --
      -------------------

      function Earliest_Fact
        (D        : Node_Id;
         Ptr      : Node_Id;
         Pinned   : Boolean;
         Top      : out Node_Id;
         Top_Fact : out Node_Id) return Node_Id
      is
         Child     : Node_Id := D;
         Lo        : Source_Ptr := No_Location;
         Null_Seen : Boolean := False;
         Par    : Node_Id;
         Result : Node_Id := Empty;
         Stop   : Boolean := False;

         function From_Source (N : Node_Id) return Boolean is
           (Comes_From_Source (N)
             or else Comes_From_Source (Original_Node (N)));
         --  True if N comes from source, or replaces a construct that does
         --  (a statement wrapped in a transient block, for example)

         function Is_Fact (M : Node_Id) return Boolean;
         --  True if M mentions Ptr (other than as its access check if Pinned)

         procedure Scan_Back (From : Node_Id; Source_Stop : Boolean);
         --  Examine From and the members of its list that precede it, up
         --  to the first one that comes from source if Source_Stop

         procedure Scan_List_Back (L : List_Id);
         --  Examine the members of L

         function Sequential_Member (N : Node_Id) return Boolean is
           (Is_List_Member (N)
             and then (Nkind (N) not in N_Subexpr
                        or else Nkind (N) in N_Procedure_Call_Statement
                                           | N_Raise_xxx_Error)
             and then Nkind (N) not in N_Case_Expression_Alternative
                                     | N_Component_Association
                                     | N_Discriminant_Association
                                     | N_Iterated_Component_Association
                                     | N_Iterated_Element_Association
                                     | N_Parameter_Association
                                     | N_Pragma_Argument_Association
                                     | N_Subtype_Indication);
         --  True if N is a statement, a declaration or an action of a list

         -------------
         -- Is_Fact --
         -------------

         function Is_Fact (M : Node_Id) return Boolean is
         begin
            --  An action made for a construct that precedes the home of D
            --  (another condition of an if statement expanded into nested
            --  if statements, for example)

            if Lo /= No_Location
              and then Sloc (M) > No_Location
              and then Get_Source_File_Index (Sloc (M)) =
                         Get_Source_File_Index (Lo)
              and then Sloc (M) < Lo
            then
               return False;

            --  An access check: of the pointer of D, the latest one before D
            --  is a fact of D (unless D is pinned: the pin checks again);
            --  of another pointer (a component of the block, for example),
            --  it is a fact of the dereference of that pointer only

            elsif Nkind (M) = N_Raise_Constraint_Error
              and then Present (Condition (M))
              and then Nkind (Condition (M)) = N_Op_Eq
              and then Nkind (Right_Opnd (Condition (M))) = N_Null
              and then Present (Etype (Left_Opnd (Condition (M))))
              and then Is_Access_Type (Etype (Left_Opnd (Condition (M))))
              and then Is_Optional_Wrapper_Access
                         (Base_Type (Etype (Left_Opnd (Condition (M)))))
            then
               if Pinned
                 or else Null_Seen
                 or else not Similar_Name (Left_Opnd (Condition (M)), Ptr)
               then
                  return False;
               end if;

               Null_Seen := True;
               return True;
            end if;

            case Nkind (M) is

               --  A declaration or an assignment: a pointer or a reference
               --  captured, a bound, a length or a discriminant held in an
               --  elementary object made by the compiler (see Is_Fact_Value),
               --  or a constraint that depends on the block. Not a copy of
               --  data (in a source object or in a composite object made by
               --  the compiler), on which no check of the access relies.

               when N_Object_Declaration =>
                  declare
                     Obj : constant Entity_Id := Defining_Identifier (M);
                     T   : constant Entity_Id := Etype (Obj);
                  begin
                     if Present (Object_Definition (M))
                       and then Mentions (Object_Definition (M), Ptr)
                     then
                        return True;

                     elsif No (Expression (M))
                       or else not Mentions (Expression (M), Ptr)
                     then
                        return False;

                     --  (not the capture of the result of a function call
                     --  by reference, Rnn : constant Acc := F (...)'
                     --  Reference: a new object, unless it may designate a
                     --  part of an actual)

                     elsif Present (T)
                       and then Is_Access_Type (T)
                       and then Nkind (Expression (M)) = N_Reference
                       and then Nkind (Prefix (Expression (M))) =
                                  N_Function_Call
                       and then not Result_May_Refer (Prefix (Expression (M)))
                     then
                        return False;

                     elsif No (T) or else Is_Access_Type (T) then
                        return True;

                     elsif Comes_From_Source (Obj)
                       or else not Is_Elementary_Type (T)
                     then
                        return False;

                     else
                        return Is_Fact_Value (M);
                     end if;
                  end;

               when N_Assignment_Statement =>
                  if not Mentions (Expression (M), Ptr) then
                     return Mentions (Name (M), Ptr);

                  elsif Is_Entity_Name (Name (M))
                    and then Present (Entity (Name (M)))
                    and then Present (Etype (Entity (Name (M))))
                  then
                     return Is_Access_Type (Etype (Entity (Name (M))))
                       or else (not Comes_From_Source (Entity (Name (M)))
                                 and then Is_Elementary_Type
                                            (Etype (Entity (Name (M))))
                                 and then Is_Fact_Value (M));
                  end if;

                  return False;

               --  A compound statement: its checks are conditional or local
               --  to it (the checks of an access are made where the access
               --  is, see Lifetime_OK), and the objects it declares are not
               --  visible after it. It is the evaluation of another construct
               --  (an if expression expanded into an if statement, for
               --  example), whose conditions do not establish facts.

               when N_Block_Statement
                  | N_Case_Statement
                  | N_If_Statement
                  | N_Loop_Statement
               =>
                  return False;

               --  The pins made for other dereferences (see Pin_Dereference)

               when N_Procedure_Call_Statement =>
                  if Is_Entity_Name (Name (M))
                    and then Present (Entity (Name (M)))
                    and then (Is_RTE (Entity (Name (M)), RE_Pin)
                               or else Is_RTE (Entity (Name (M)), RE_Unpin))
                  then
                     return False;
                  end if;

                  --  (not the reads of the pointer pinned by the pins of
                  --  other dereferences: the pin checks again)

                  return Mentions (M, Ptr, Skip_Pinned => True);

               when others =>
                  return Mentions (M, Ptr);
            end case;
         end Is_Fact;

         ---------------
         -- Scan_Back --
         ---------------

         procedure Scan_Back (From : Node_Id; Source_Stop : Boolean) is
            M : Node_Id := From;
         begin
            while Present (M) loop
               exit when Source_Stop and then From_Source (M);

               if Is_Fact (M) then
                  Result   := M;
                  Top_Fact := M;
               end if;

               Prev (M);
            end loop;
         end Scan_Back;

         --------------------
         -- Scan_List_Back --
         --------------------

         procedure Scan_List_Back (L : List_Id) is
         begin
            if Present (L) and then not Is_Empty_List (L) then
               Scan_Back (Last (L), Source_Stop => False);
            end if;
         end Scan_List_Back;

      --  Start of processing for Earliest_Fact

      begin
         Top      := Empty;
         Top_Fact := Empty;

         --  The home of D: the innermost statement or declaration that comes
         --  from source and contains D, or the outermost expression that
         --  comes from source and contains D if the construct that contains
         --  that expression is made by the compiler. The facts of D are made
         --  for its home (the checks and bounds are made where the nodes
         --  being checked are), so an action that starts before the home in
         --  the source is not one.

         declare
            X : Node_Id := D;

            function Lowest (Nod : Node_Id) return Traverse_Result;
            --  Lower Lo to the location of Nod if Nod comes from source and
            --  is in the same file

            function Lowest (Nod : Node_Id) return Traverse_Result is
            begin
               if Comes_From_Source (Nod)
                 and then Sloc (Nod) > No_Location
                 and then Get_Source_File_Index (Sloc (Nod)) =
                            Get_Source_File_Index (Lo)
                 and then Sloc (Nod) < Lo
               then
                  Lo := Sloc (Nod);
               end if;

               return OK;
            end Lowest;

            procedure Search is new Traverse_Proc (Lowest);

            function Lowest_Sloc (N : Node_Id) return Source_Ptr;
            --  The lowest location of the nodes of N that come from source

            -----------------
            -- Lowest_Sloc --
            -----------------

            function Lowest_Sloc (N : Node_Id) return Source_Ptr is
               Saved  : constant Source_Ptr := Lo;
               Result : Source_Ptr;
            begin
               Lo := Sloc (N);
               Search (N);
               Result := Lo;
               Lo := Saved;
               return Result;
            end Lowest_Sloc;

            N2, N3 : Node_Id;

         begin
            while Present (X) loop

               --  An action inserted before the construct of D (the capture
               --  of a bound of a loop, for example): that construct is the
               --  home of D

               if not From_Source (X)
                 and then Sequential_Member (X)
                 and then Sloc (D) > No_Location
               then
                  N2 := Next (X);
                  while Present (N2) and then not From_Source (N2) loop
                     Next (N2);
                  end loop;

                  if Present (N2) then
                     N3 := Next (N2);
                     while Present (N3) and then not From_Source (N3) loop
                        Next (N3);
                     end loop;

                     if Sloc (N2) > No_Location
                       and then Get_Source_File_Index (Sloc (N2)) =
                                  Get_Source_File_Index (Sloc (D))
                       and then Lowest_Sloc (N2) <= Sloc (D)
                       and then (No (N3)
                                  or else Sloc (N3) <= No_Location
                                  or else Sloc (D) < Lowest_Sloc (N3))
                     then
                        X := N2;
                     end if;
                  end if;
               end if;

               if From_Source (X)
                 and then (Sequential_Member (X)
                            or else (Nkind (X) in N_Subexpr
                                      and then Present (Parent (X))
                                      and then not From_Source (Parent (X))))
               then
                  --  The lowest location of the nodes that come from
                  --  source in the construct (its first token, or lower)

                  Lo := Sloc (X);

                  if Lo > No_Location then
                     Search (X);
                  end if;

                  exit;
               end if;

               exit when Nkind (X) in N_Entry_Body
                                    | N_Package_Body
                                    | N_Subprogram_Body
                                    | N_Task_Body;
               X := Parent (X);
            end loop;
         end;

         loop
            Par := Parent (Child);
            exit when No (Par);

            if Sequential_Member (Child) then
               Top      := Child;
               Top_Fact := Child;

               --  The actions made for a construct precede it, after the
               --  previous statement or declaration that comes from
               --  source

               Scan_Back (Prev (Child), Source_Stop => True);

               --  The innermost statement or declaration that comes from
               --  source: the facts are in the actions made for it

               Stop := From_Source (Child);
            end if;

            case Nkind (Par) is
               when N_Expression_With_Actions =>
                  if Child = Expression (Par) then
                     Scan_List_Back (Actions (Par));
                  end if;

               when N_And_Then
                  | N_Or_Else
               =>
                  if Child = Right_Opnd (Par) then
                     Scan_List_Back (Actions (Par));
                  end if;

               when N_If_Expression =>
                  if Child = Next (First (Expressions (Par))) then
                     Scan_List_Back (Then_Actions (Par));
                  elsif Present (Next (First (Expressions (Par))))
                    and then Child = Next (Next (First (Expressions (Par))))
                  then
                     Scan_List_Back (Else_Actions (Par));
                  end if;

               when N_Case_Expression_Alternative =>
                  if Child = Expression (Par) then
                     Scan_List_Back (Actions (Par));
                  end if;

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  if Child = Condition (Par) then
                     Scan_List_Back (Condition_Actions (Par));
                  end if;

               when others =>
                  null;
            end case;

            exit when Stop
              or else Nkind (Par) in N_Compilation_Unit
                                   | N_Entry_Body
                                   | N_Package_Body
                                   | N_Package_Specification
                                   | N_Protected_Body
                                   | N_Subprogram_Body
                                   | N_Task_Body;

            Child := Par;
         end loop;

         return Result;
      end Earliest_Fact;

      -------------------------
      -- Facts_Before_Pin_OK --
      -------------------------

      function Facts_Before_Pin_OK
        (D   : Node_Id;
         Pin : Node_Id;
         Ptr : Node_Id) return Lifetime_Result
      is
         Calls    : constant Elist_Id := New_Elmt_List;
         Finals   : constant Elist_Id := New_Elmt_List;
         C        : Node_Id;
         Elmt     : Elmt_Id;
         F        : Node_Id;
         M        : Node_Id;
         Top      : Node_Id;
         Top_Fact : Node_Id;

      begin
         F := Earliest_Fact (D, Ptr, True, Top, Top_Fact);

         if No (F) or else No (Top) or else not Before (F, Pin) then
            return (True, Empty);
         end if;

         M := Top_Fact;
         loop
            Collect_Calls (M, Calls, Finals);
            exit when M = Top;
            Next (M);

            if No (M) then
               return (False, Empty);
            end if;
         end loop;

         Elmt := First_Elmt (Calls);
         while Present (Elmt) loop
            C := Node (Elmt);

            if In_Shared_Subtree (C) or else Between (C, False, F, Pin) then
               Last_Fact := F;
               return (False, C);
            end if;

            Next_Elmt (Elmt);
         end loop;

         Elmt := First_Elmt (Finals);
         while Present (Elmt) loop
            C := Node (Elmt);

            if Between (C, True, F, Pin) then
               Last_Fact := F;
               return (False, C);
            end if;

            Next_Elmt (Elmt);
         end loop;

         return (True, Empty);
      end Facts_Before_Pin_OK;

      -----------------------
      -- Mutable_Dependent --
      -----------------------

      function Mutable_Dependent (D : Node_Id) return Boolean is

         function Chain_Dependent
           (Start : Node_Id;
            Depth : Nat) return Boolean;
         --  True if the name of which Start is a prefix goes through such a
         --  component, or if it is renamed and a use of the renaming that
         --  follows the renaming in its list does

         ---------------------
         -- Chain_Dependent --
         ---------------------

         function Chain_Dependent
           (Start : Node_Id;
            Depth : Nat) return Boolean
         is
            Child : Node_Id := Start;
            Par   : Node_Id;
            Ren   : Entity_Id;
            Found : Boolean := False;
            M     : Node_Id;

            function Visit (Nod : Node_Id) return Traverse_Result;
            --  Look for a use of Ren whose name goes through such a
            --  component

            -----------
            -- Visit --
            -----------

            function Visit (Nod : Node_Id) return Traverse_Result is
            begin
               --  (not a check, whose reference dies there: the uses that
               --  rely on it are examined)

               if Nkind (Nod) in N_Raise_xxx_Error then
                  return Skip;

               elsif Is_Entity_Name (Nod)
                 and then Entity (Nod) = Ren
                 and then Chain_Dependent (Nod, Depth + 1)
               then
                  Found := True;
                  return Abandon;
               end if;

               return OK;
            end Visit;

            procedure Search is new Traverse_Proc (Visit);

         begin
            loop
               Par := Parent (Child);

               --  A renaming of the name (made by the compiler, for example
               --  for the actual of a call or for the prefix of a component
               --  that needs a discriminant check): its uses

               if Present (Par)
                 and then Nkind (Par) = N_Object_Renaming_Declaration
                 and then Name (Par) = Child
                 and then Is_List_Member (Par)
                 and then Depth < 4
               then
                  Ren := Defining_Identifier (Par);
                  M   := Next (Par);
                  while Present (M) and then not Found loop
                     Search (M);
                     Next (M);
                  end loop;

                  return Found;
               end if;

               exit when No (Par)
                 or else Nkind (Par) not in N_Indexed_Component
                                          | N_Selected_Component
                                          | N_Slice
                 or else Prefix (Par) /= Child;

               --  (not a component of the designated object of an access
               --  value, which is constrained by its initial value, RM
               --  4.8(6/3))

               if Nkind (Par) = N_Selected_Component then
                  --  (the pointer of an optional component read for its
                  --  dereference, directly or captured for its pin, which
                  --  checks the discriminants of the name again, see Pin_
                  --  Dereference and Make_Variant_Rechecks)

                  if Is_Optional_Wrapper (Base_Type (Etype (Par)))
                    and then Nkind (Parent (Par)) = N_Selected_Component
                    and then Prefix (Parent (Par)) = Par
                    and then
                      (Nkind (Parent (Parent (Par))) = N_Explicit_Dereference
                        or else
                          (Nkind (Parent (Parent (Par))) = N_Object_Declaration
                            and then Expression (Parent (Parent (Par))) =
                                       Parent (Par)
                            and then not Comes_From_Source
                                       (Defining_Identifier
                                          (Parent (Parent (Par))))))
                  then
                     return False;

                  elsif Is_Dependent_Component_Of_Mutable_Object (Par) then
                     return True;
                  end if;

               elsif Is_Dependent_Component_Of_Mutable_Object (Child) then
                  return True;
               end if;

               Child := Par;
            end loop;

            return False;
         end Chain_Dependent;

      --  Start of processing for Mutable_Dependent

      begin
         return Chain_Dependent (D, 0);
      end Mutable_Dependent;

      ----------------------
      -- Mutable_Facts_OK --
      ----------------------

      function Mutable_Facts_OK
        (D   : Node_Id;
         Ptr : Node_Id) return Lifetime_Result
      is
         Calls  : constant Elist_Id := New_Elmt_List;
         Ends   : constant Elist_Id := New_Elmt_List;
         Exempt : constant Elist_Id := New_Elmt_List;
         Extra  : constant Elist_Id := New_Elmt_List;
         Finals : constant Elist_Id := New_Elmt_List;

         C     : Node_Id;
         E     : Elmt_Id;
         Elmt  : Elmt_Id;
         F     : Node_Id := Empty;
         F_Top : Node_Id := Empty;
         Known : Boolean := True;
         M     : Node_Id;
         X     : Node_Id;

         function From_Source (N : Node_Id) return Boolean is
           (Comes_From_Source (N)
             or else Comes_From_Source (Original_Node (N)));
         --  True if N comes from source, or replaces a construct that does

         function Is_Discriminant_Fact (M : Node_Id) return Boolean;
         --  True if M reads a discriminant through a name that may denote
         --  the pointer Ptr (a discriminant check, a discriminant or a bound
         --  that depends on it captured in a constant)

         --------------------------
         -- Is_Discriminant_Fact --
         --------------------------

         function Is_Discriminant_Fact (M : Node_Id) return Boolean is
            Found : Boolean := False;

            function Visit (Nod : Node_Id) return Traverse_Result;
            --  Look for P.Discr with P that may denote Ptr

            -----------
            -- Visit --
            -----------

            function Visit (Nod : Node_Id) return Traverse_Result is
            begin
               if Nkind (Nod) = N_Selected_Component
                 and then Present (Entity (Selector_Name (Nod)))
                 and then Ekind (Entity (Selector_Name (Nod))) =
                            E_Discriminant
               then
                  --  (the prefix, or a prefix of it, or the name that it
                  --  renames, through the pointer)

                  declare
                     P : Node_Id := Prefix (Nod);
                  begin
                     for J in 1 .. 64 loop
                        if Mentions (P, Ptr) then
                           Found := True;
                           return Abandon;

                        elsif Is_Entity_Name (P)
                          and then Present (Entity (P))
                          and then Ekind (Entity (P)) in E_Constant
                                                       | E_Variable
                          and then Present (Renamed_Object (Entity (P)))
                          and then Nkind (Renamed_Object (Entity (P))) in
                                     N_Subexpr
                        then
                           P := Renamed_Object (Entity (P));

                        elsif Nkind (P) in N_Explicit_Dereference
                                         | N_Indexed_Component
                                         | N_Selected_Component
                                         | N_Slice
                        then
                           P := Prefix (P);

                        else
                           exit;
                        end if;
                     end loop;
                  end;
               end if;

               return OK;
            end Visit;

            procedure Search is new Traverse_Proc (Visit);

         begin
            if Nkind (M) in N_Subprogram_Body
                          | N_Package_Body
                          | N_Package_Declaration
            then
               return False;
            end if;

            Search (M);
            return Found;
         end Is_Discriminant_Fact;

      --  Start of processing for Mutable_Facts_OK

      begin
         --  The earliest such fact among the members of the lists that
         --  precede the members that contain D, going up to the innermost
         --  statement or declaration that comes from source, whose
         --  preceding actions (made for it, after the previous statement or
         --  declaration that comes from source) are included (as for
         --  Earliest_Fact)

         X := D;
         while Present (X)
           and then Nkind (X) not in N_Subprogram_Body
                                   | N_Package_Body
                                   | N_Task_Body
                                   | N_Entry_Body
                                   | N_Protected_Body
         loop
            --  (an action after its home statement, the copy back of an
            --  actual after the call for example: the home statement and
            --  its preceding actions are examined)

            if Is_List_Member (X) then
               declare
                  Home_Seen : Boolean := From_Source (X);
               begin
                  M := Prev (X);
                  while Present (M) loop
                     if From_Source (M) then
                        exit when Home_Seen;
                        Home_Seen := True;
                     end if;

                     if Is_Discriminant_Fact (M) then
                        F     := M;
                        F_Top := X;
                     end if;

                     Prev (M);
                  end loop;

                  exit when Home_Seen;
               end;
            end if;

            X := Parent (X);
         end loop;

         --  Or, after the member that contains D (a renaming of the name of
         --  D, for example), up to the next statement or declaration that
         --  comes from source (where the reference is used)

         if No (F) then
            X := D;
            while Present (X) and then not Is_List_Member (X) loop
               X := Parent (X);
            end loop;

            if Present (X) and then not From_Source (X) then
               M := Next (X);
               while Present (M) loop
                  if No (F) and then Is_Discriminant_Fact (M) then
                     F := M;
                  end if;

                  F_Top := M;
                  exit when From_Source (M);
                  Next (M);
               end loop;
            end if;
         end if;

         --  (no such fact before the use: nothing can be stale)

         if No (F) then
            return (True, Empty);
         end if;

         Reference_Ends (D, Ends, Exempt, Extra, 0, Known);

         if not Known then
            return (False, Empty);
         end if;

         --  The calls of the members of the list from F to the member that
         --  contains D, and of the code that uses an object holding the
         --  reference after them (only those that may come between F and
         --  an end of the reference matter, see below)

         M := F;
         loop
            Collect_Calls (M, Calls, Finals);
            exit when M = F_Top;
            Next (M);

            if No (M) then
               return (False, Empty);
            end if;
         end loop;

         Elmt := First_Elmt (Extra);
         while Present (Elmt) loop
            Collect_Calls (Node (Elmt), Calls, Finals);
            Next_Elmt (Elmt);
         end loop;

         Elmt := First_Elmt (Calls);
         while Present (Elmt) loop
            C := Node (Elmt);

            if not Contains (Exempt, C) then
               if In_Shared_Subtree (C) or else Loop_Between (D, C, F) then
                  Last_Fact := F;
                  return (False, C);
               end if;

               E := First_Elmt (Ends);
               while Present (E) loop
                  if Between (C, False, F, Node (E)) then
                     Last_Fact := F;
                     return (False, C);
                  end if;

                  Next_Elmt (E);
               end loop;
            end if;

            Next_Elmt (Elmt);
         end loop;

         Elmt := First_Elmt (Finals);
         while Present (Elmt) loop
            C := Node (Elmt);

            E := First_Elmt (Ends);
            while Present (E) loop
               if Between (C, True, F, Node (E)) then
                  Last_Fact := F;
                  return (False, C);
               end if;

               Next_Elmt (E);
            end loop;

            Next_Elmt (Elmt);
         end loop;

         return (True, Empty);
      end Mutable_Facts_OK;

      ------------------
      -- Hoisted_Slot --
      ------------------

      function Hoisted_Slot (D : Node_Id; Pin : out Node_Id) return Entity_Id
      is
         P    : constant Node_Id := Prefix (D);
         Decl : Node_Id;
         M    : Node_Id;
         Slot : Entity_Id := Empty;
         Tmp  : Entity_Id;
         Pins : Boolean := False;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for Pin (Tmp.all'Address) and Slot := Tmp

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
            A : Node_Id;
         begin
            if Nkind (Nod) = N_Procedure_Call_Statement
              and then Is_Entity_Name (Name (Nod))
              and then Is_RTE (Entity (Name (Nod)), RE_Pin)
              and then Present (Parameter_Associations (Nod))
            then
               A := First (Parameter_Associations (Nod));

               if Nkind (A) = N_Attribute_Reference
                 and then Attribute_Name (A) = Name_Address
                 and then Nkind (Prefix (A)) = N_Explicit_Dereference
                 and then Is_Entity_Name (Prefix (Prefix (A)))
                 and then Entity (Prefix (Prefix (A))) = Tmp
               then
                  Pins := True;
               end if;

            elsif Nkind (Nod) = N_Assignment_Statement
              and then Is_Entity_Name (Expression (Nod))
              and then Entity (Expression (Nod)) = Tmp
              and then Is_Entity_Name (Name (Nod))
            then
               Slot := Entity (Name (Nod));
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

      begin
         Pin := Empty;

         if not Is_Entity_Name (P) or else No (Entity (P)) then
            return Empty;
         end if;

         Tmp  := Entity (P);
         Decl := Parent (Tmp);

         if Comes_From_Source (Tmp)
           or else Ekind (Tmp) /= E_Constant
           or else Nkind (Decl) /= N_Object_Declaration
           or else not Is_List_Member (Decl)
           or else No (Expression (Decl))
         then
            return Empty;
         end if;

         --  Tmp : constant TNIR := Ptr;
         --  [constraint_error when Tmp = null]
         --  if Tmp /= Slot then ... Pin (Tmp.all'Address); Slot := Tmp; ...

         M := Next (Decl);

         if Present (M) and then Nkind (M) = N_Raise_Constraint_Error then
            Next (M);
         end if;

         if No (M) or else Nkind (M) /= N_If_Statement then
            return Empty;
         end if;

         Search (M);

         if Pins and then Present (Slot) then
            Pin := Decl;
            return Slot;
         end if;

         return Empty;
      end Hoisted_Slot;

      -----------------------
      -- In_Shared_Subtree --
      -----------------------

      function In_Shared_Subtree (D : Node_Id) return Boolean is
         X : Node_Id;
      begin
         if D > Reach_Counts.Last then
            return True;
         elsif Reach_Counts.Table (D) /= 1 then
            return True;
         end if;

         X := D;
         while Present (Parent (X)) loop
            if Parent (X) > Reach_Counts.Last
              or else Reach_Counts.Table (Parent (X)) = 0
              or else not Is_Child_Of (X, Parent (X))
            then
               return True;
            end if;

            X := Parent (X);
            exit when Nkind (X) = N_Compilation_Unit;
         end loop;

         return False;
      end In_Shared_Subtree;

      ----------------------
      -- Is_Repin_Release --
      ----------------------

      function Is_Repin_Release (N : Node_Id) return Boolean is
         Found : Boolean := False;
         L     : Node_Id;
         P     : Node_Id;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for a call that may execute user code other than such
         --  releases

         function Has_User_Code_Call_List (L : List_Id) return Boolean;
         --  True if a member of L has a call that may execute user code

         -----------------------------
         -- Has_User_Code_Call_List --
         -----------------------------

         function Has_User_Code_Call_List (L : List_Id) return Boolean is
            M : Node_Id;
         begin
            if Present (L) then
               M := First (L);
               while Present (M) loop
                  if Has_User_Code_Call (M) then
                     return True;
                  end if;

                  Next (M);
               end loop;
            end if;

            return False;
         end Has_User_Code_Call_List;

         function Is_Unpin_If (Nod : Node_Id) return Boolean is
           (Nkind (Nod) = N_If_Statement
             and then Nkind (Condition (Nod)) = N_Function_Call
             and then Is_Entity_Name (Name (Condition (Nod)))
             and then Present (Entity (Name (Condition (Nod))))
             and then Is_RTE (Entity (Name (Condition (Nod))), RE_Unpin));
         --  True if Nod is if Unpin (...) then <release> end if;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Found then
               return Abandon;
            elsif Is_Unpin_If (Nod) then
               return Skip;
            elsif Is_User_Code_Node (Nod) then
               Found := True;
               return Abandon;
            elsif Nkind (Nod) = N_If_Expression
              and then (Has_User_Code_Call_List (Then_Actions (Nod))
                         or else Has_User_Code_Call_List (Else_Actions (Nod)))
            then
               Found := True;
               return Abandon;
            elsif Nkind (Nod) in N_Elsif_Part | N_Iteration_Scheme
              and then Has_User_Code_Call_List (Condition_Actions (Nod))
            then
               Found := True;
               return Abandon;
            elsif Nkind (Nod) = N_Subprogram_Body then
               return Skip;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

      begin
         if not Is_Unpin_If (N) then
            return False;
         end if;

         --  In the actions of the prefix of a pinned dereference

         P := Parent (N);
         while Present (P) and then Nkind (P) = N_If_Statement loop
            P := Parent (P);
         end loop;

         if No (P)
           or else Nkind (P) /= N_Expression_With_Actions
           or else Nkind (Parent (P)) /= N_Explicit_Dereference
           or else Prefix (Parent (P)) /= P
         then
            return False;
         end if;

         --  The innermost loop

         L := Parent (P);
         while Present (L) and then Nkind (L) /= N_Loop_Statement loop
            if Nkind (L) in N_Entry_Body
                          | N_Package_Body
                          | N_Subprogram_Body
                          | N_Task_Body
            then
               return False;
            end if;

            L := Parent (L);
         end loop;

         if No (L) then
            return False;
         end if;

         Search (L);
         return not Found;
      end Is_Repin_Release;

      -----------------
      -- Lifetime_OK --
      -----------------

      function Lifetime_OK (D : Node_Id) return Lifetime_Result is
         Ptr    : constant Node_Id  := Pointer_Of (D);
         Origin : constant Node_Id  := Pointer_Origin (D);
         Calls  : constant Elist_Id := New_Elmt_List;
         Ends   : constant Elist_Id := New_Elmt_List;
         Exempt : constant Elist_Id := New_Elmt_List;
         Extra  : constant Elist_Id := New_Elmt_List;
         Finals : constant Elist_Id := New_Elmt_List;

         C        : Node_Id;
         Elmt     : Elmt_Id;
         F        : Node_Id;
         M        : Node_Id;
         OK       : Boolean := True;
         Top      : Node_Id;
         Top_Fact : Node_Id;

         function In_Lifetime (C : Node_Id; Final : Boolean) return Boolean;
         --  True if C (a call, or the end of block C if Final) may be
         --  evaluated between F and one of the ends of the reference

         function In_Roots (N : Node_Id) return Boolean;
         --  True if N is in a member of the list of Top from Top_Fact to Top

         -----------------
         -- In_Lifetime --
         -----------------

         function In_Lifetime (C : Node_Id; Final : Boolean) return Boolean
         is
            E : Elmt_Id := First_Elmt (Ends);
         begin
            if Loop_Between (D, C, F) then
               return True;
            end if;

            while Present (E) loop
               if Between (C, Final, F, Node (E)) then
                  return True;
               end if;

               Next_Elmt (E);
            end loop;

            return False;
         end In_Lifetime;

         --------------
         -- In_Roots --
         --------------

         function In_Roots (N : Node_Id) return Boolean is
            X : Node_Id := Top_Fact;
         begin
            loop
               if Is_Ancestor_Node (X, N) then
                  return True;
               end if;

               exit when X = Top;
               Next (X);
               exit when No (X);
            end loop;

            return False;
         end In_Roots;

      --  Start of processing for Lifetime_OK

      begin
         if No (Origin) then
            return (False, Empty);
         end if;

         F := Earliest_Fact (D, Ptr, False, Top, Top_Fact);

         if No (Top) then
            return (False, Empty);
         elsif No (F) then
            F := D;
         end if;

         --  The pointer captured in an object before the actions examined:
         --  the lifetime starts at its declaration, which must precede a
         --  member of a list that contains D

         if Origin /= D and then not In_Roots (Origin) then
            M := D;
            while Present (M)
              and then not (Is_List_Member (M)
                             and then List_Containing (M) =
                                        List_Containing (Origin))
            loop
               M := Parent (M);
            end loop;

            if No (M) then
               return (False, Empty);
            end if;

            Top      := M;
            Top_Fact := Origin;
            F        := Origin;

            if not In_Roots (Origin) then
               return (False, Empty);
            end if;
         end if;

         Reference_Ends (D, Ends, Exempt, Extra, 0, OK);

         if not OK then
            return (False, Empty);
         end if;

         M := Top_Fact;
         loop
            Collect_Calls (M, Calls, Finals);
            exit when M = Top;
            Next (M);

            if No (M) then
               return (False, Empty);
            end if;
         end loop;

         Elmt := First_Elmt (Extra);
         while Present (Elmt) loop
            if not In_Roots (Node (Elmt)) then
               Collect_Calls (Node (Elmt), Calls, Finals);
            end if;

            Next_Elmt (Elmt);
         end loop;

         Elmt := First_Elmt (Calls);
         while Present (Elmt) loop
            C := Node (Elmt);

            if Contains (Exempt, C) then
               null;
            elsif In_Shared_Subtree (C) or else In_Lifetime (C, False) then
               Last_Fact := F;
               return (False, C);
            end if;

            Next_Elmt (Elmt);
         end loop;

         Elmt := First_Elmt (Finals);
         while Present (Elmt) loop
            C := Node (Elmt);

            if In_Lifetime (C, True) then
               Last_Fact := F;
               return (False, C);
            end if;

            Next_Elmt (Elmt);
         end loop;

         return (True, Empty);
      end Lifetime_OK;

      ------------------
      -- Loop_Between --
      ------------------

      function Loop_Between (X, C, F : Node_Id) return Boolean is
         L : Node_Id := Parent (X);
      begin
         while Present (L) loop
            if Nkind (L) in N_Iterated_Component_Association
                          | N_Iterated_Element_Association
                          | N_Loop_Statement
                          | N_Quantified_Expression
              and then Is_Ancestor_Node (L, C)
              and then not Is_Ancestor_Node (L, F)
            then
               return True;
            end if;

            exit when Nkind (L) in N_Entry_Body
                                 | N_Package_Body
                                 | N_Subprogram_Body
                                 | N_Task_Body;
            L := Parent (L);
         end loop;

         return False;
      end Loop_Between;

      --------------
      -- Mentions --
      --------------

      function Mentions
        (M           : Node_Id;
         Ptr         : Node_Id;
         Skip_Pinned : Boolean := False) return Boolean
      is
         Found : Boolean := False;

         procedure Scan_List (L : List_Id);
         --  Scan the nodes of L

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Process one node

         procedure Scan is new Traverse_Proc (Visit);

         ---------------
         -- Scan_List --
         ---------------

         procedure Scan_List (L : List_Id) is
            Nod : Node_Id;
         begin
            if Present (L) then
               Nod := First (L);
               while Present (Nod) and then not Found loop
                  Scan (Nod);
                  Next (Nod);
               end loop;
            end if;
         end Scan_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Found then
               return Abandon;
            end if;

            if Skip_Pinned
              and then Nkind (Nod) = N_Explicit_Dereference
              and then Present (Pin_Call_Of (Nod))
            then
               return Skip;
            end if;

            if ((Nkind (Nod) = N_Selected_Component
                  and then Chars (Selector_Name (Nod)) =
                             Wrapper_Component_Name)
                or else (Is_Entity_Name (Nod)
                          and then Present (Entity (Nod))
                          and then Ekind (Entity (Nod)) in E_Constant
                                                         | E_Variable))
              and then Similar_Name (Nod, Ptr)
            then
               Found := True;
               return Abandon;
            end if;

            case Nkind (Nod) is
               when N_If_Expression =>
                  Scan_List (Then_Actions (Nod));
                  Scan_List (Else_Actions (Nod));

               when N_Elsif_Part
                  | N_Iteration_Scheme
               =>
                  Scan_List (Condition_Actions (Nod));

               when N_Subprogram_Body =>
                  return Skip;

               when others =>
                  null;
            end case;

            return (if Found then Abandon else OK);
         end Visit;

      --  Start of processing for Mentions

      begin
         Scan (M);
         return Found;
      end Mentions;

      -----------------
      -- Pin_Call_Of --
      -----------------

      function Pin_Call_Of (D : Node_Id) return Node_Id is
         Result : Node_Id := Empty;
         Tmp    : Entity_Id := Empty;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for the call Pin (Tmp.all'Address) (not the pins of the
         --  dereferences nested in the actions)

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
            A : Node_Id;
         begin
            if Nkind (Nod) = N_Procedure_Call_Statement
              and then Is_Entity_Name (Name (Nod))
              and then Is_RTE (Entity (Name (Nod)), RE_Pin)
              and then Present (Parameter_Associations (Nod))
            then
               A := First (Parameter_Associations (Nod));

               if Nkind (A) = N_Attribute_Reference
                 and then Nkind (Prefix (A)) = N_Explicit_Dereference
                 and then Is_Entity_Name (Prefix (Prefix (A)))
                 and then Entity (Prefix (Prefix (A))) = Tmp
               then
                  Result := Nod;
                  return Abandon;
               end if;
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

      begin
         if Nkind (Prefix (D)) = N_Expression_With_Actions
           and then Is_Entity_Name (Expression (Prefix (D)))
         then
            Tmp := Entity (Expression (Prefix (D)));
            Search (Prefix (D));
         end if;

         return Result;
      end Pin_Call_Of;

      ----------------
      -- Pointer_Of --
      ----------------

      function Pointer_Of (D : Node_Id) return Node_Id is
      begin
         return Canonical (Prefix (D));
      end Pointer_Of;

      --------------------
      -- Reference_Ends --
      --------------------

      procedure Reference_Ends
        (R      : Node_Id;
         Ends   : Elist_Id;
         Exempt : Elist_Id;
         Extra  : Elist_Id;
         Depth  : Nat;
         Known  : in out Boolean)
      is
         Addr : Boolean := False;
         --  Set once the value is the address of (or an access to) a part
         --  of the block

         E    : Node_Id := R;
         P    : Node_Id;
         Call : Node_Id;

         procedure Carrier (Decl : Node_Id; Obj : Entity_Id);
         --  Decl declares (or sets) Obj, which holds the reference: add the
         --  ends of the uses of Obj in its scope after Decl

         function Carries (Obj : Entity_Id) return Boolean;
         --  True if Obj, set from the value, holds a reference: an object
         --  of an access type, an object that holds an address, or an
         --  object made by the compiler of a type with optional parts or
         --  access parts (its bitwise copy designates the blocks of the
         --  source until it is adjusted)

         function Flows (N : Node_Id) return Boolean;
         --  True if the value of N designates a part of the block (it is not
         --  a copy of an elementary value)

         function Formal_Of (Call : Node_Id; Act : Node_Id) return Entity_Id;
         --  The formal of Call for its actual Act, or Empty if unknown

         -------------
         -- Carries --
         -------------

         function Carries (Obj : Entity_Id) return Boolean is
            T : constant Entity_Id := Etype (Obj);
         begin
            if No (T) or else Is_Access_Type (T) or else Addr then
               return True;
            elsif Comes_From_Source (Obj) or else Is_Elementary_Type (T) then
               return False;
            else
               return Is_Optional_Wrapper (Base_Type (T))
                 or else Has_Optional_Component (Base_Type (T))
                 or else Has_Access_Values (T);
            end if;
         end Carries;

         -------------
         -- Carrier --
         -------------

         procedure Carrier (Decl : Node_Id; Obj : Entity_Id) is
            Copy : constant Boolean :=
              Present (Etype (Obj))
                and then not Is_Access_Type (Etype (Obj))
                and then not Addr
                and then (Is_Optional_Wrapper (Base_Type (Etype (Obj)))
                           or else Has_Optional_Component
                                     (Base_Type (Etype (Obj))));
            Members : Elist_Id;
            Uses    : Elist_Id;
            M       : Node_Id;
            Elmt    : Elmt_Id;
            U       : Elmt_Id;
            Pending : constant Elist_Id := New_Elmt_List;

            function Collect (Nod : Node_Id) return Traverse_Result;
            --  Append the references to Obj to Uses

            procedure Collect_List (L : List_Id);
            --  Process the nodes of L

            procedure Search is new Traverse_Proc (Collect);

            -------------
            -- Collect --
            -------------

            function Collect (Nod : Node_Id) return Traverse_Result is
            begin
               if Is_Entity_Name (Nod) and then Entity (Nod) = Obj then
                  Append_Elmt (Nod, Uses);
               end if;

               case Nkind (Nod) is
                  when N_If_Expression =>
                     Collect_List (Then_Actions (Nod));
                     Collect_List (Else_Actions (Nod));

                  when N_Elsif_Part
                     | N_Iteration_Scheme
                  =>
                     Collect_List (Condition_Actions (Nod));

                  when others =>
                     null;
               end case;

               return OK;
            end Collect;

            ------------------
            -- Collect_List --
            ------------------

            procedure Collect_List (L : List_Id) is
               Nod : Node_Id;
            begin
               if Present (L) then
                  Nod := First (L);
                  while Present (Nod) loop
                     Search (Nod);
                     Next (Nod);
                  end loop;
               end if;
            end Collect_List;

            --  Local variables

            L   : List_Id;
            Par : Node_Id;

         --  Start of processing for Carrier

         begin
            if Depth >= 12 then
               Known := False;
               return;
            end if;

            Append_Elmt (Decl, Ends);

            --  The members of the scope of Obj after Decl

            Members := New_Elmt_List;
            L   := List_Containing (Decl);
            Par := Parent (Decl);

            if not Is_List_Member (Decl) then
               Known := False;
               return;
            end if;

            if Nkind (Par) in N_And_Then
                            | N_Case_Expression_Alternative
                            | N_Elsif_Part
                            | N_Expression_With_Actions
                            | N_If_Expression
                            | N_Iteration_Scheme
                            | N_Or_Else
            then
               M := Next (Decl);
               while Present (M) loop
                  Append_Elmt (M, Members);
                  Next (M);
               end loop;

               case Nkind (Par) is
                  when N_And_Then | N_Or_Else =>
                     Append_Elmt (Right_Opnd (Par), Members);
                  when N_Case_Expression_Alternative
                     | N_Expression_With_Actions
                  =>
                     Append_Elmt (Expression (Par), Members);
                  when N_Elsif_Part | N_Iteration_Scheme =>
                     Append_Elmt (Condition (Par), Members);
                  when N_If_Expression =>
                     if L = Then_Actions (Par) then
                        Append_Elmt
                          (Next (First (Expressions (Par))), Members);
                     else
                        Append_Elmt
                          (Next (Next (First (Expressions (Par)))), Members);
                     end if;
                  when others =>
                     null;
               end case;
            else
               Members := Following (Decl);
            end if;

            Elmt := First_Elmt (Members);
            while Present (Elmt) and then Known loop
               M := Node (Elmt);

               --  The adjustment of a copy made by the compiler: the copy
               --  then owns its own blocks (see Calls_In)

               if Copy
                 and then Nkind (M) = N_Procedure_Call_Statement
                 and then Is_Entity_Name (Name (M))
                 and then Present (First_Actual (M))
                 and then Is_Entity_Name (First_Actual (M))
                 and then Entity (First_Actual (M)) = Obj
                 and then
                   (Is_TSS (Entity (Name (M)), TSS_Deep_Adjust)
                     or else
                       (Present (First_Formal (Entity (Name (M))))
                         and then Entity (Name (M)) =
                                    Optional_Wrapper_Adjust
                                      (Base_Type
                                        (Etype
                                          (First_Formal
                                            (Entity (Name (M))))))))
               then
                  Append_Elmt (M, Exempt);

                  while not Is_Empty_Elmt_List (Pending) loop
                     Append_Elmt (Node (First_Elmt (Pending)), Extra);
                     Remove_Elmt (Pending, First_Elmt (Pending));
                  end loop;

                  exit;
               end if;

               Append_Elmt (M, Pending);
               Uses := New_Elmt_List;
               Search (M);

               if not Is_Empty_Elmt_List (Uses) then

                  --  The members up to this one are part of the lifetime

                  while not Is_Empty_Elmt_List (Pending) loop
                     Append_Elmt (Node (First_Elmt (Pending)), Extra);
                     Remove_Elmt (Pending, First_Elmt (Pending));
                  end loop;

                  U := First_Elmt (Uses);
                  while Present (U) and then Known loop
                     Reference_Ends
                       (Node (U), Ends, Exempt, Extra, Depth + 1, Known);
                     Next_Elmt (U);
                  end loop;
               end if;

               Next_Elmt (Elmt);
            end loop;
         end Carrier;

         -----------
         -- Flows --
         -----------

         function Flows (N : Node_Id) return Boolean is
            T : constant Entity_Id := Etype (N);
         begin
            if N = R or else Addr or else No (T) then
               return True;
            elsif Is_Elementary_Type (T) then
               return False;
            else
               return True;
            end if;
         end Flows;

         ---------------
         -- Formal_Of --
         ---------------

         function Formal_Of (Call : Node_Id; Act : Node_Id) return Entity_Id
         is
            A : Node_Id;
            F : Entity_Id;
         begin
            if not Is_Entity_Name (Name (Call))
              or else No (Entity (Name (Call)))
              or else not Is_Overloadable (Entity (Name (Call)))
            then
               return Empty;
            end if;

            A := First_Actual (Call);
            F := First_Formal (Entity (Name (Call)));
            while Present (A) and then Present (F) loop
               if A = Act then
                  return F;
               end if;

               Next_Actual (A);
               Next_Formal (F);
            end loop;

            return Empty;
         end Formal_Of;

      --  Start of processing for Reference_Ends

      begin
         loop
            P := Parent (E);

            if No (P) then
               Known := False;
               return;
            end if;

            --  The call of an actual given in a parameter association

            Call := Empty;

            if Nkind (P) = N_Parameter_Association then
               Call := Parent (P);
            elsif Nkind (P) in N_Entry_Call_Statement
                             | N_Function_Call
                             | N_Procedure_Call_Statement
              and then E /= Name (P)
            then
               Call := P;
            end if;

            --  A copy of an elementary value: the reference ends when it is
            --  read, unless the value is passed by reference, written or
            --  renamed

            if not Flows (E) then
               if Present (Call) then
                  declare
                     F : constant Entity_Id := Formal_Of (Call, E);
                  begin
                     if No (F) or else not Is_Passed_By_Copy (F) then
                        Append_Elmt (Call, Ends);
                     else
                        Append_Elmt (E, Ends);
                     end if;
                  end;

               elsif Nkind (P) = N_Assignment_Statement and then E = Name (P)
               then
                  Append_Elmt (P, Ends);

               elsif Nkind (P) = N_Object_Renaming_Declaration then
                  Carrier (P, Defining_Identifier (P));

               elsif Nkind (P) = N_Attribute_Reference
                 and then E = Prefix (P)
                 and then Get_Attribute_Id (Attribute_Name (P)) in
                            Attribute_Access
                          | Attribute_Address
                          | Attribute_Unchecked_Access
                          | Attribute_Unrestricted_Access
               then
                  Addr := True;
                  E    := P;
                  goto Continue;

               else
                  Append_Elmt (E, Ends);
               end if;

               return;
            end if;

            if Present (Call) then
               declare
                  F : constant Entity_Id := Formal_Of (Call, E);
               begin
                  --  Copied before the call

                  if not Addr
                    and then Present (F)
                    and then Is_Passed_By_Copy (F)
                  then
                     Append_Elmt (E, Ends);
                     return;
                  end if;

                  --  Passed by reference: used during the call, and after
                  --  it if the result may designate a part of the actual

                  Append_Elmt (Call, Ends);

                  if Nkind (Call) = N_Function_Call
                    and then Result_May_Refer (Call)
                  then
                     E := Call;
                     goto Continue;
                  end if;

                  return;
               end;
            end if;

            case Nkind (P) is
               when N_Indexed_Component
                  | N_Selected_Component
                  | N_Slice
               =>
                  if E = Prefix (P) then
                     E := P;
                  else
                     Append_Elmt (P, Ends);
                     return;
                  end if;

               --  The dereference of an access value made from the reference
               --  (the inline check of a discriminant-dependent component,
               --  (do ... in X'Reference).all, see Inline_Discriminant_
               --  Check) denotes the referenced object again

               when N_Explicit_Dereference =>
                  Addr := False;
                  E    := P;

               when N_Expression_With_Actions
                  | N_Qualified_Expression
                  | N_Type_Conversion
                  | N_Unchecked_Type_Conversion
               =>
                  E := P;

               when N_If_Expression =>
                  if E = First (Expressions (P)) then
                     Append_Elmt (P, Ends);
                     return;
                  end if;

                  E := P;

               when N_Case_Expression_Alternative =>
                  E := Parent (P);

               when N_Attribute_Reference =>
                  if Get_Attribute_Id (Attribute_Name (P)) in
                       Attribute_Access
                     | Attribute_Address
                     | Attribute_Unchecked_Access
                     | Attribute_Unrestricted_Access
                  then
                     Addr := True;
                     E    := P;
                  else
                     Append_Elmt (P, Ends);
                     return;
                  end if;

               when N_Reference =>
                  Addr := True;
                  E    := P;

               --  A component of an aggregate: a copy, unless the value is
               --  an access or an address, which the aggregate then holds

               when N_Component_Association
                  | N_Iterated_Component_Association
               =>
                  if Addr then
                     E := Parent (P);
                  else
                     Append_Elmt (Parent (P), Ends);
                     return;
                  end if;

               when N_Aggregate
                  | N_Extension_Aggregate
               =>
                  if Addr then
                     E := P;
                  else
                     Append_Elmt (P, Ends);
                     return;
                  end if;

               when N_Object_Declaration =>
                  if E = Expression (P)
                    and then Carries (Defining_Identifier (P))
                  then
                     Carrier (P, Defining_Identifier (P));
                  else
                     Append_Elmt (P, Ends);
                  end if;

                  return;

               when N_Object_Renaming_Declaration =>
                  Carrier (P, Defining_Identifier (P));
                  return;

               when N_Assignment_Statement =>
                  if E = Expression (P)
                    and then Is_Entity_Name (Name (P))
                    and then Present (Entity (Name (P)))
                    and then Ekind (Entity (Name (P))) in E_Constant
                                                         | E_Variable
                    and then Carries (Entity (Name (P)))
                  then
                     Carrier (P, Entity (Name (P)));
                  else
                     Append_Elmt (P, Ends);
                  end if;

                  return;

               --  An address or an access compared, or used in arithmetic

               when N_Op
                  | N_Membership_Test
               =>
                  if Addr
                    and then Present (Etype (P))
                    and then not Is_Boolean_Type (Etype (P))
                  then
                     E := P;
                  else
                     Append_Elmt (P, Ends);
                     return;
                  end if;

               --  Allocators, statements: the value is used (copied) there,
               --  unless it is an access or an address (whose further uses
               --  are not known)

               when others =>
                  if Addr then
                     Known := False;
                  else
                     Append_Elmt (P, Ends);
                  end if;

                  return;
            end case;

            <<Continue>>
         end loop;
      end Reference_Ends;

      ------------------
      -- Pointer_Root --
      ------------------

      function Pointer_Root (Ptr : Node_Id) return Entity_Id is
         X : Node_Id := Ptr;
      begin
         for J in 1 .. 64 loop
            X := Canonical (X);

            case Nkind (X) is
               when N_Explicit_Dereference
                  | N_Indexed_Component
                  | N_Selected_Component
                  | N_Slice
               =>
                  X := Prefix (X);

               when N_Expanded_Name
                  | N_Identifier
               =>
                  return Entity (X);

               when others =>
                  return Empty;
            end case;
         end loop;

         return Empty;
      end Pointer_Root;

      ------------------
      -- Same_Pointer --
      ------------------

      function Same_Pointer (A, B : Node_Id) return Boolean is
         X : constant Node_Id := Canonical (A);
         Y : constant Node_Id := Canonical (B);

         function Same_Index (I, J : Node_Id) return Boolean;
         --  True if indexes I and J have the same value

         ----------------
         -- Same_Index --
         ----------------

         function Same_Index (I, J : Node_Id) return Boolean is
         begin
            if Compile_Time_Known_Value (I)
              and then Compile_Time_Known_Value (J)
            then
               return Expr_Value (I) = Expr_Value (J);

            elsif Is_Entity_Name (I)
              and then Is_Entity_Name (J)
              and then Present (Entity (I))
              and then Entity (I) = Entity (J)
            then
               return Ekind (Entity (I)) in E_Constant | E_In_Parameter;
            end if;

            return False;
         end Same_Index;

         I : Node_Id;
         J : Node_Id;

      begin
         if X = Y then
            return True;
         elsif Nkind (X) /= Nkind (Y) then
            return False;
         end if;

         case Nkind (X) is
            when N_Expanded_Name
               | N_Identifier
            =>
               return Present (Entity (X))
                 and then Entity (X) = Entity (Y)
                 and then Is_Object (Entity (X));

            when N_Selected_Component =>
               return Present (Entity (Selector_Name (X)))
                 and then Entity (Selector_Name (X)) =
                            Entity (Selector_Name (Y))
                 and then Same_Pointer (Prefix (X), Prefix (Y));

            when N_Explicit_Dereference =>
               return Same_Pointer (Prefix (X), Prefix (Y));

            when N_Indexed_Component =>
               I := First (Expressions (X));
               J := First (Expressions (Y));
               while Present (I) and then Present (J) loop
                  if not Same_Index (I, J) then
                     return False;
                  end if;

                  Next (I);
                  Next (J);
               end loop;

               return No (I)
                 and then No (J)
                 and then Same_Pointer (Prefix (X), Prefix (Y));

            when others =>
               return False;
         end case;
      end Same_Pointer;

      ------------------
      -- Similar_Name --
      ------------------

      function Similar_Name (A, B : Node_Id) return Boolean is
         X : constant Node_Id := Canonical (A);
         Y : constant Node_Id := Canonical (B);

      begin
         if X = Y then
            return True;
         elsif Nkind (X) /= Nkind (Y) then
            return False;
         end if;

         case Nkind (X) is
            when N_Expanded_Name
               | N_Identifier
            =>
               return Present (Entity (X)) and then Entity (X) = Entity (Y);

            when N_Selected_Component =>
               return Present (Entity (Selector_Name (X)))
                 and then Entity (Selector_Name (X)) =
                            Entity (Selector_Name (Y))
                 and then Similar_Name (Prefix (X), Prefix (Y));

            when N_Explicit_Dereference
               | N_Indexed_Component
               | N_Slice
            =>
               return Similar_Name (Prefix (X), Prefix (Y));

            when others =>
               return False;
         end case;
      end Similar_Name;

      ----------------------
      -- Unpinned_Between --
      ----------------------

      function Unpinned_Between (Slot : Entity_Id; A, B : Node_Id)
        return Boolean
      is
         Anc   : constant Elist_Id := New_Elmt_List;
         CA    : Node_Id;
         Found : Boolean := False;
         X     : Node_Id;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for Slot := null between A and B

         procedure Search_List (L : List_Id);
         --  Process the nodes of L

         function Assigns_Null (Body_N : Node_Id) return Boolean;
         --  True if Body_N contains Slot := null

         procedure Search is new Traverse_Proc (Visit);

         ------------------
         -- Assigns_Null --
         ------------------

         function Assigns_Null (Body_N : Node_Id) return Boolean is
            Hit : Boolean := False;

            function Look (Nod : Node_Id) return Traverse_Result;
            --  Abandon at Slot := null

            function Look (Nod : Node_Id) return Traverse_Result is
            begin
               if Nkind (Nod) = N_Assignment_Statement
                 and then Is_Entity_Name (Name (Nod))
                 and then Entity (Name (Nod)) = Slot
                 and then Nkind (Expression (Nod)) = N_Null
               then
                  Hit := True;
                  return Abandon;
               end if;

               return OK;
            end Look;

            procedure Scan_Body is new Traverse_Proc (Look);

         begin
            Scan_Body (Body_N);
            return Hit;
         end Assigns_Null;

         -----------------
         -- Search_List --
         -----------------

         procedure Search_List (L : List_Id) is
            Nod : Node_Id;
         begin
            if Present (L) then
               Nod := First (L);
               while Present (Nod) and then not Found loop
                  Search (Nod);
                  Next (Nod);
               end loop;
            end if;
         end Search_List;

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
         begin
            if Found then
               return Abandon;

            --  A finalizer runs at the end of the block or body that it
            --  finalizes: it removes the pin between A and B if that block
            --  contains A but not B

            elsif Nkind (Nod) = N_Subprogram_Body then
               if Is_Finalizer (Unique_Defining_Entity (Nod))
                 and then Assigns_Null (Nod)
               then
                  declare
                     P : Node_Id := Parent (Nod);
                  begin
                     while Present (P)
                       and then Nkind (P) not in N_Block_Statement
                                               | N_Entry_Body
                                               | N_Package_Body
                                               | N_Subprogram_Body
                                               | N_Task_Body
                     loop
                        P := Parent (P);
                     end loop;

                     if Present (P)
                       and then Is_Ancestor_Node (P, A)
                       and then not Is_Ancestor_Node (P, B)
                     then
                        Found := True;
                        return Abandon;
                     end if;
                  end;
               end if;

               return Skip;

            elsif Nkind (Nod) = N_If_Expression then
               Search_List (Then_Actions (Nod));
               Search_List (Else_Actions (Nod));

            elsif Nkind (Nod) in N_Elsif_Part | N_Iteration_Scheme then
               Search_List (Condition_Actions (Nod));

            elsif Nkind (Nod) = N_Assignment_Statement
              and then Is_Entity_Name (Name (Nod))
              and then Entity (Name (Nod)) = Slot
              and then Nkind (Expression (Nod)) = N_Null
              and then not Before (Nod, A)
              and then not Before (B, Nod)
            then
               Found := True;
               return Abandon;
            end if;

            return (if Found then Abandon else OK);
         end Visit;

      begin
         X := A;
         while Present (X) loop
            Append_Elmt (X, Anc);
            X := Parent (X);
         end loop;

         CA := B;
         while Present (CA) and then not Contains (Anc, CA) loop
            CA := Parent (CA);
         end loop;

         if No (CA) then
            return True;
         end if;

         Search (CA);
         return Found;
      end Unpinned_Between;

      -------------------
      -- Verified_Slot --
      -------------------

      function Verified_Slot (D : Node_Id) return Entity_Id is
         P        : constant Node_Id := Prefix (D);
         Checked  : Boolean := False;
         Rechecks : Nat := 0;
         Pins    : Boolean := False;
         Slot    : Entity_Id := Empty;
         Tmp     : Entity_Id;
         Decl    : Node_Id;

         function Visit (Nod : Node_Id) return Traverse_Result;
         --  Look for Pin (Tmp.all'Address) and Slot := Tmp

         -----------
         -- Visit --
         -----------

         function Visit (Nod : Node_Id) return Traverse_Result is
            A : Node_Id;
         begin
            if Nkind (Nod) = N_Raise_Constraint_Error
              and then Present (Condition (Nod))
              and then Nkind (Condition (Nod)) = N_Op_Eq
              and then Is_Entity_Name (Left_Opnd (Condition (Nod)))
              and then Entity (Left_Opnd (Condition (Nod))) = Tmp
              and then Nkind (Right_Opnd (Condition (Nod))) = N_Null
            then
               Checked := True;

            elsif Nkind (Nod) = N_Procedure_Call_Statement
              and then Is_Entity_Name (Name (Nod))
              and then Is_RTE (Entity (Name (Nod)), RE_Pin)
              and then Present (Parameter_Associations (Nod))
            then
               A := First (Parameter_Associations (Nod));

               if Nkind (A) = N_Attribute_Reference
                 and then Attribute_Name (A) = Name_Address
                 and then Nkind (Prefix (A)) = N_Explicit_Dereference
                 and then Is_Entity_Name (Prefix (Prefix (A)))
                 and then Entity (Prefix (Prefix (A))) = Tmp
               then
                  Pins := True;
               end if;

            elsif Nkind (Nod) = N_Assignment_Statement
              and then Is_Entity_Name (Expression (Nod))
              and then Entity (Expression (Nod)) = Tmp
              and then Is_Entity_Name (Name (Nod))
            then
               Slot := Entity (Name (Nod));
            end if;

            return OK;
         end Visit;

         procedure Search is new Traverse_Proc (Visit);

         Act : Node_Id;

      begin
         if Nkind (P) /= N_Expression_With_Actions
           or else not Is_Entity_Name (Expression (P))
           or else No (Entity (Expression (P)))
           or else Is_Empty_List (Actions (P))
         then
            return Empty;
         end if;

         Tmp  := Entity (Expression (P));
         Decl := First (Actions (P));

         --  The discriminant checks made again before the pointer is read
         --  (see Pin_Dereference)

         while Present (Decl)
           and then Nkind (Decl) = N_Raise_Constraint_Error
           and then Reason (Decl) =
                      UI_From_Int (RT_Exception_Code'Pos
                                     (CE_Discriminant_Check_Failed))
         loop
            Rechecks := Rechecks + 1;
            Next (Decl);
         end loop;

         if No (Decl)
           or else Nkind (Decl) /= N_Object_Declaration
           or else Defining_Identifier (Decl) /= Tmp
           or else No (Expression (Decl))
         then
            return Empty;
         end if;

         --  One for each component of the name of the pointer that depends
         --  on a discriminant that may change

         declare
            Q      : Node_Id := Expression (Decl);
            Needed : Nat := 0;
         begin
            loop
               case Nkind (Q) is
                  when N_Selected_Component =>
                     if Needs_Variant_Recheck (Q) then
                        Needed := Needed + 1;
                     end if;

                     Q := Prefix (Q);

                  when N_Indexed_Component
                     | N_Slice
                  =>
                     Q := Prefix (Q);

                  when N_Qualified_Expression
                     | N_Type_Conversion
                     | N_Unchecked_Type_Conversion
                  =>
                     Q := Expression (Q);

                  when others =>
                     exit;
               end case;
            end loop;

            if Rechecks < Needed then
               return Empty;
            end if;
         end;

         Act := Next (Decl);
         while Present (Act) loop
            Search (Act);
            Next (Act);
         end loop;

         --  The access check must be made again where the pointer is read
         --  (the access checks made before are not facts of a pinned
         --  dereference, see Earliest_Fact)

         return (if Pins and then Checked then Slot else Empty);
      end Verified_Slot;

      --  Local variables

      Unit_Total : Nat;

   --  Start of processing for Verify_Pins

   begin
      if not Null_Inclusions_Used
        or else Operating_Mode /= Generate_Code
        or else Serious_Errors_Detected > 0
      then
         return;
      end if;

      for U in Main_Unit .. Last_Unit loop
         if Present (Cunit (U))
           and then In_Extended_Main_Source_Unit (Cunit (U))
         then
            Counts   := (others => 0);
            Inline_Check_Rejections := 0;
            Rejected     := No_Elist;
            Reasons      := No_Elist;
            Reject_Calls := No_Elist;
            Reject_Facts := No_Elist;

            --  First the number of times each node is reached, then the
            --  verdicts

            Reach_Counts.Set_Last (Last_Node_Id);

            for J in First_Node_Id .. Reach_Counts.Last loop
               Reach_Counts.Table (J) := 0;
            end loop;

            Root_Pins.Reset;
            Foreign_Children := New_Elmt_List;
            Verify_Tree (Cunit (U), Counting => True);

            --  A node reached once, through a construct that holds it but is
            --  not its parent: its parent is a construct that has been
            --  rewritten (a check removed after it was built with a part of
            --  the tree, for example). The construct through which it is
            --  reached is its parent.

            declare
               Elmt : Elmt_Id := First_Elmt (Foreign_Children);
               C    : Node_Id;
            begin
               while Present (Elmt) loop
                  C := Node (Elmt);
                  Next_Elmt (Elmt);

                  if C <= Reach_Counts.Last
                    and then Reach_Counts.Table (C) = 1
                  then
                     Set_Parent (C, Node (Elmt));
                  end if;

                  Next_Elmt (Elmt);
               end loop;
            end;

            Verify_Tree (Cunit (U), Counting => False);

            if Debug_Flag_Underscore_OO then
               Unit_Total := 0;

               for V in Verdict loop
                  Unit_Total := Unit_Total + Counts (V);
               end loop;

               Write_Str ("optional dereferences of ");
               Write_Unit_Name (Unit_Name (U));
               Write_Str (":");
               Write_Int (Unit_Total);
               Write_Eol;

               for V in Verdict loop
                  Write_Str ("  ");
                  Write_Str
                    (case V is
                        when V_Pinned           => "pinned",
                        when V_E1               => "elided E1 (no call)",
                        when V_E2               =>
                          "elided E2 (by-copy actual)",
                        when V_Copy_In          => "elided copy-in",
                        when V_E5               => "elided E5 (sequenced)",
                        when V_Null_Check       => "elided null check",
                        when V_Fresh            => "elided fresh temporary",
                        when V_Facts            => "elided facts",
                        when V_No_Region_Needed => "no region needed",
                        when V_Support          => "type support",
                        when V_Suppressed       => "suppressed",
                        when V_Not_A_Reference  => "not a reference",
                        when V_Rejected         => "rejected");
                  Write_Str (": ");
                  Write_Int (Counts (V));
                  Write_Eol;
               end loop;

               if Present (Rejected) then
                  declare
                     Elmt : Elmt_Id := First_Elmt (Rejected);
                     R_El : Elmt_Id := First_Elmt (Reasons);
                     C_El : Elmt_Id := First_Elmt (Reject_Calls);
                     F_El : Elmt_Id := First_Elmt (Reject_Facts);
                  begin
                     while Present (Elmt) loop
                        Write_Str ("  rejected at ");
                        Write_Location (Sloc (Node (Elmt)));
                        Write_Str (" (reason ");
                        Write_Int (UI_To_Int (Intval (Node (R_El))));
                        Write_Str (")");

                        if Node (C_El) /= Node (Elmt) then
                           Write_Str (" call at ");
                           Write_Location (Sloc (Node (C_El)));
                           Write_Str (" ");
                           Write_Str (Node_Kind'Image (Nkind (Node (C_El))));
                        end if;

                        if Node (F_El) /= Node (Elmt) then
                           Write_Str (" fact at ");
                           Write_Location (Sloc (Node (F_El)));
                           Write_Str (" ");
                           Write_Str (Node_Kind'Image (Nkind (Node (F_El))));
                        end if;

                        if Present (Windows.Get (Node (Elmt))) then
                           Write_Str (" window from ");
                           Write_Location
                             (Sloc (Node (First_Elmt
                                      (Windows.Get (Node (Elmt))))));
                           Write_Str (" ");
                           Write_Str (Node_Kind'Image
                             (Nkind (Node (First_Elmt
                                      (Windows.Get (Node (Elmt)))))));
                        end if;
                        Write_Eol;
                        Next_Elmt (Elmt);
                        Next_Elmt (R_El);
                        Next_Elmt (C_El);
                        Next_Elmt (F_El);
                     end loop;
                  end;
               end if;
            end if;
         end if;
      end loop;
   end Verify_Pins;

   ---------------------------
   -- Warn_On_Null_Excluded --
   ---------------------------

   procedure Warn_On_Null_Excluded (Typ : Entity_Id; Pred : Node_Id) is
      function Has_Null (N : Node_Id) return Boolean;
      --  True if an operand of N, a comparison or membership test, is null
      --  and the other one is the current instance of Typ.

      --------------
      -- Has_Null --
      --------------

      function Has_Null (N : Node_Id) return Boolean is
         L : constant Node_Id := Left_Opnd (N);
         R : Node_Id          := Right_Opnd (N);

         function Is_Instance (N : Node_Id) return Boolean is
           (Nkind (N) = N_Identifier and then Chars (N) = Chars (Typ));

      begin
         if Present (R) then
            return (Is_Instance (L) and then Nkind (R) = N_Null)
              or else (Nkind (L) = N_Null and then Is_Instance (R));
         end if;

         --  A membership test with several alternatives

         R := First (Alternatives (N));
         while Present (R) and then Nkind (R) /= N_Null loop
            Next (R);
         end loop;

         return Is_Instance (L) and then Present (R);
      end Has_Null;

   --  Start of processing for Warn_On_Null_Excluded

   begin
      --  The template has been checked

      if not Is_Optional_Type (Base_Type (Typ)) or else In_Instance then
         return;
      end if;

      if Nkind (Pred) in N_And_Then | N_Op_And then
         Warn_On_Null_Excluded (Typ, Left_Opnd  (Pred));
         Warn_On_Null_Excluded (Typ, Right_Opnd (Pred));

      elsif (Nkind (Pred) in N_Op_Ne | N_Not_In and then Has_Null (Pred))
        or else (Nkind (Pred) = N_Op_Not
                  and then Nkind (Right_Opnd (Pred)) in N_Op_Eq | N_In
                  and then Has_Null (Right_Opnd (Pred)))
      then
         Error_Msg_N ("predicate is not applied to null??", Pred);
         Error_Msg_N
           ("\\use `NOT NULL` or a subtype without null to exclude it??",
            Pred);
      end if;
   end Warn_On_Null_Excluded;

   ----------------------
   -- Wrap_Pinned_Loop --
   ----------------------

   procedure Wrap_Pinned_Loop (N : Node_Id; Iter : Entity_Id) is
      Loc   : constant Source_Ptr := Sloc (N);
      Decls : constant List_Id    := New_List;

      Blk     : Node_Id;
      E_Fst   : Elmt_Id;
      E_Ren   : Elmt_Id;
      E_Unp   : Elmt_Id;
      First_D : Node_Id;
      Nod     : Node_Id;
      Nxt     : Node_Id;
      Unpins  : List_Id;

   begin
      if No (Loop_Renamings) then
         return;
      end if;

      E_Ren := First_Elmt (Loop_Renamings);
      E_Unp := First_Elmt (Loop_Unpins);
      E_Fst := First_Elmt (Loop_Firsts);
      while Present (E_Ren) and then Node (E_Ren) /= Iter loop
         Next_Elmt (E_Ren);
         Next_Elmt (E_Unp);
         Next_Elmt (E_Fst);
      end loop;

      if No (E_Ren) then
         return;
      end if;

      Unpins  := Statements (Handled_Statement_Sequence (Node (E_Unp)));
      First_D := Node (E_Fst);
      Set_Statements (Handled_Statement_Sequence (Node (E_Unp)), No_List);

      Remove_Elmt (Loop_Renamings, E_Ren);
      Remove_Elmt (Loop_Unpins, E_Unp);
      Remove_Elmt (Loop_Firsts, E_Fst);

      --  The declarations made before the loop for it, from the first slot
      --  to the loop (the renaming, the iterator and the cursor of a loop
      --  over a container, ...), are moved into the block, so that the
      --  cleanup also removes the pins if they raise an exception.

      if Is_List_Member (N)
        and then Present (First_D)
        and then Is_List_Member (First_D)
        and then List_Containing (First_D) = List_Containing (N)
      then
         Nod := First_D;
         while Present (Nod) and then Nod /= N loop
            Nxt := Next (Nod);
            Remove (Nod);
            Append_To (Decls, Nod);
            Nod := Nxt;
         end loop;
      end if;

      --  Generate:
      --    declare
      --       <Decls>
      --    begin
      --       <N>
      --    at end
      --       <Unpins>
      --    end;

      Blk :=
        Make_Block_Statement (Loc,
          Declarations               => Decls,
          Handled_Statement_Sequence =>
            Make_Handled_Sequence_Of_Statements (Loc,
              Statements => New_List (Relocate_Node (N))));
      Set_Cleanup_Actions (Blk, Unpins);

      Rewrite (N, Blk);
      Analyze (N);
   end Wrap_Pinned_Loop;

   ----------------------------
   -- Wrapper_Component_Name --
   ----------------------------

   function Wrapper_Component_Name return Name_Id is
   begin
      if Component_Name = No_Name then
         Component_Name := Name_Find ("_p");
      end if;

      return Component_Name;
   end Wrapper_Component_Name;

   --------------------------
   -- Within_First_Subtype --
   --------------------------

   function Within_First_Subtype (S : Entity_Id) return Boolean is
      T : constant Entity_Id := First_Subtype (S);
      A : Entity_Id          := S;

   begin
      --  Nothing outside of T: a base type, or a type without constraint

      if T = Base_Type (T) then
         return True;
      end if;

      --  S is T with other constraints, possibly in several steps, each of
      --  which is checked when the subtype is declared.

      while Present (A) loop
         if A = T then
            return True;
         end if;

         A := Ancestor_Subtype (A);
      end loop;

      return Subtypes_Statically_Compatible (S, T);
   end Within_First_Subtype;

   ------------------
   -- Wrapped_Type --
   ------------------

   function Wrapped_Type (Typ : Entity_Id) return Entity_Id is
      T : Entity_Id := Typ;

   begin
      --  The subtype that renames the actual in an instance is declared as
      --  subtype E is Actual (see Sem_Ch12.Instantiate_Type), with Generic_
      --  Parent_Type set (Is_Generic_Actual_Type is reset at the end of the
      --  instance, but E may be named after it, through a formal package or
      --  from an instance of a child unit); the actual may itself rename the
      --  actual of an enclosing instance.

      while Nkind (Parent (T)) = N_Subtype_Declaration
        and then Defining_Identifier (Parent (T)) = T
        and then (Is_Generic_Actual_Type (T)
                   or else Present (Generic_Parent_Type (Parent (T))))
        and then Is_Entity_Name (Subtype_Indication (Parent (T)))
        and then Present (Entity (Subtype_Indication (Parent (T))))
        and then Is_Type (Entity (Subtype_Indication (Parent (T))))
      loop
         T := Entity (Subtype_Indication (Parent (T)));
      end loop;

      return T;
   end Wrapped_Type;

   -------------------
   -- Wrapper_Scope --
   -------------------

   function Wrapper_Scope (Decl : Node_Id) return Entity_Id is
      function Declared_By_Decl (S : Entity_Id) return Boolean;
      --  True if the declaration of subprogram or entry S is Decl or is
      --  within Decl (the profile of S is being analyzed).

      ----------------------
      -- Declared_By_Decl --
      ----------------------

      function Declared_By_Decl (S : Entity_Id) return Boolean is
         P : Node_Id := Parent (S);

      begin
         while Present (P) loop
            if P = Decl then
               return True;
            end if;

            P := Parent (P);
         end loop;

         return False;
      end Declared_By_Decl;

      --  Local variables

      S : Entity_Id := Current_Scope;

   --  Start of processing for Wrapper_Scope

   begin
      while Present (S) and then S /= Standard_Standard loop
         if Is_Type (S)
           or else (Is_Subprogram_Or_Entry (S) and then Declared_By_Decl (S))
         then
            S := Scope (S);
         else
            exit;
         end if;
      end loop;

      return S;
   end Wrapper_Scope;

   -------------------------------
   -- Use_Optional_Value_Prefix --
   -------------------------------

   function Use_Optional_Value_Prefix (N : Node_Id) return Boolean is
      P    : constant Node_Id      := Prefix (N);
      Attr : constant Attribute_Id := Get_Attribute_Id (Attribute_Name (N));
      Par  : constant Node_Id      := Parent (N);
      V    : Entity_Id;

   begin
      --  The current instance of an optional array subtype in its predicate

      if Attr in Attribute_First
              | Attribute_Last
              | Attribute_Length
              | Attribute_Range
        and then Is_Entity_Name (P)
        and then Present (Entity (P))
        and then Is_Type (Entity (P))
        and then Is_Optional_Wrapper (Base_Type (Entity (P)))
        and then Is_Current_Instance (P)
      then
         Rewrite_Optional_Prefix (P);
         return True;
      end if;

      if not Null_Inclusions_Used
        or else not Comes_From_Source (N)
        or else not Is_Value_Attribute (Attr)
        or else not Is_Entity_Name (P)
        or else No (Entity (P))
        or else not Is_Type (Entity (P))
        or else not Is_Optional_Type (Entity (P))
        or else Is_Generic_Actual_Type (Entity (P))
        or else Has_Predicates (Entity (P))
      then
         return False;
      end if;

      V := Excluded_Null_Subtype (Entity (P));

      if No (V) or else not Is_Scalar_Type (V) then
         return False;
      end if;

      case Attr is

         --  Whether T'Base includes null is an open question: only its values
         --  are used in T'Base'First.

         when Attribute_Base =>
            if Nkind (Par) /= N_Attribute_Reference
              or else Prefix (Par) /= N
              or else not Is_Value_Attribute
                            (Get_Attribute_Id (Attribute_Name (Par)))
              or else Get_Attribute_Id (Attribute_Name (Par)) in
                        Attribute_Base
                      | Attribute_Image
                      | Attribute_Value
                      | Attribute_Wide_Image
                      | Attribute_Wide_Value
                      | Attribute_Wide_Wide_Image
                      | Attribute_Wide_Wide_Value
            then
               return False;
            end if;

         --  The image of null is defined, but T'Image (3) is that of V, which
         --  may be static.

         when Attribute_Image
            | Attribute_Wide_Image
            | Attribute_Wide_Wide_Image
         =>
            if No (Expressions (N))
              or else not Has_Compatible_Type (First (Expressions (N)), V)
            then
               return False;
            end if;

         --  The value may be null

         when Attribute_Value
            | Attribute_Wide_Value
            | Attribute_Wide_Wide_Value
         =>
            return False;

         when others =>
            null;
      end case;

      --  A predicate given later to the subtype would be ignored

      Append_New_Elmt (Entity (P), Bypassed_Subtypes);

      --  As in Exclude_Optional_Null, the name does not change

      Set_Entity (P, V);
      Set_Etype  (P, V);
      return True;
   end Use_Optional_Value_Prefix;

   ------------------------
   -- Volatile_Copy_Back --
   ------------------------

   function Volatile_Copy_Back
     (Actual    : Node_Id;
      Validated : Boolean := False) return List_Id
   is
      Loc : constant Source_Ptr := Sloc (Actual);
      A   : Node_Id := Actual;
      Asn : Node_Id;
      Elm : Elmt_Id;
      Res : List_Id;
      Tmp : Entity_Id;

   begin
      if No (Volatile_Copies) then
         return No_List;
      end if;

      if Validated and then Is_Validation_Variable_Reference (A) then
         A := Validated_Object (Entity (Unqual_Conv (A)));
      end if;

      while Nkind (A) in N_Type_Conversion | N_Unchecked_Type_Conversion loop
         A := Expression (A);
      end loop;

      if Nkind (A) /= N_Selected_Component
        or else not Is_Entity_Name (Prefix (A))
      then
         return No_List;
      end if;

      Tmp := Entity (Prefix (A));
      Elm := First_Elmt (Volatile_Copies);
      while Present (Elm) loop
         if Node (Elm) = Tmp then
            Res :=
              New_Copy_List_Tree
                (Actions (Node (Next_Elmt (Next_Elmt (Elm)))));

            Asn :=
              Make_Assignment_Statement (Loc,
                Name       =>
                  New_Occurrence_Of (Node (Next_Elmt (Elm)), Loc),
                Expression => New_Occurrence_Of (Tmp, Loc));
            Set_Assignment_OK (Name (Asn));
            Set_Suppress_Assignment_Checks (Asn);
            Append_To (Res, Asn);
            return Res;
         end if;

         Elm := Next_Elmt (Next_Elmt (Next_Elmt (Elm)));
      end loop;

      return No_List;
   end Volatile_Copy_Back;

end Optional_Objects;
