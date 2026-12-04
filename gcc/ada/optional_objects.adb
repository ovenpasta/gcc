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
with Atree;          use Atree;
with Checks;         use Checks;
with Einfo.Entities; use Einfo.Entities;
with Einfo.Utils;    use Einfo.Utils;
with Elists;         use Elists;
with Errout;         use Errout;
with Exp_Ch4;        use Exp_Ch4;
with Exp_Ch7;        use Exp_Ch7;
with Exp_Tss;        use Exp_Tss;
with Exp_Util;       use Exp_Util;
with Ghost;          use Ghost;
with Lib;            use Lib;
with Nlists;         use Nlists;
with Nmake;          use Nmake;
with Opt;            use Opt;
with Restrict;       use Restrict;
with Rident;         use Rident;
with Rtsfind;        use Rtsfind;
with Sem;            use Sem;
with Sem_Aux;        use Sem_Aux;
with Sem_Cat;        use Sem_Cat;
with Sem_Ch8;        use Sem_Ch8;
with Sem_Eval;       use Sem_Eval;
with Sem_Mech;       use Sem_Mech;
with Sem_Res;        use Sem_Res;
with Sem_Type;       use Sem_Type;
with Sem_Util;       use Sem_Util;
with Sinfo.Nodes;    use Sinfo.Nodes;
with Sinfo.Utils;    use Sinfo.Utils;
with Snames;         use Snames;
with Stand;          use Stand;
with Tbuild;         use Tbuild;
with Ttypes;         use Ttypes;
with Uintp;          use Uintp;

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

   function Build_Wrapper
     (Typ    : Entity_Id;
      Desig  : Entity_Id;
      Decl   : Node_Id;
      Loc    : Source_Ptr;
      Shared : Boolean) return Entity_Id;
   --  Build, insert before declaration Decl and analyze the access type, the
   --  wrapper type and the declarations of the Adjust and Finalize procedures
   --  and of the equality function of an optional wrapper of type Typ, whose
   --  access type designates Desig (Typ itself or its incomplete view), and
   --  return the wrapper. If Shared is True, the wrapper gets the Ghost mode
   --  of Typ and is recorded as the optional wrapper of Typ, for reuse by
   --  other null inclusions. Otherwise it belongs to the ignored Ghost code
   --  being analyzed, is removed with it, and is not recorded.

   function Call_May_Run_User_Code (N : Node_Id) return Boolean;
   --  N is a subprogram or entry call. Return True unless it is known not to
   --  execute user code: a call to the run-time library (see Is_Safe_Run_
   --  Time_Entity), or to a subprogram of an optional wrapper or a deep
   --  adjust or finalize procedure of a type whose designated or component
   --  types do not reach user code (see Type_May_Run_User_Code).

   function Check_Wrapped_Type (Typ : Entity_Id; Loc : Source_Ptr)
     return Boolean;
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

   function Existing_Wrapper (Typ : Entity_Id) return Entity_Id;
   --  Return the optional wrapper of Typ (or of its incomplete view) if there
   --  is one that can be used at the current point, otherwise Empty.

   function In_Current_Unit (Typ : Entity_Id; N : Node_Id) return Boolean;
   --  True if type Typ is declared in the compilation unit containing node N,
   --  in its spec (if N is in a body) or in one of its subunits.

   function In_Ignored_Ghost_Scope (E : Entity_Id) return Boolean;
   --  True if entity E is declared in an ignored Ghost scope, whose code is
   --  removed at the end of the compilation (see Ghost).

   function Insertion_Point (Context : Node_Id) return Node_Id;
   --  Return the declaration, contained in a declarative list, before which
   --  the declarations of an optional wrapper used in Context (see
   --  Legal_Null_Inclusion) are to be inserted, or Empty if there is none.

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

   function Is_Known_Safe_Type (T : Entity_Id) return Boolean;
   --  True if T is one of the language-defined types with controlled parts
   --  whose operations (copy, finalization, equality, the subprograms of
   --  their packages) execute no user code: Unbounded_String and its wide
   --  variants, the wide sets and mappings of characters, big numbers.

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

   function Same_Name (A, B : Node_Id) return Boolean;
   --  True if A and B are the same name without side effects: the same
   --  object, the same components of the same name, the dereferences of the
   --  same name, the same static indexes of the same name
   --  True if pins and release checks are generated at this point: optional
   --  objects are used, the expander is active, the interference check is
   --  not suppressed, and the current subprogram is not one of those of the
   --  optional wrappers.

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
   --  True if Typ is an optional wrapper type, or a record or array type with
   --  a component for which Has_Default_Optional_Part holds, unless image or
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
   --  The objects that hold the pins of declarations, to be cleaned up by
   --  the enclosing scope if it is left by an exception (see Process_Pin_
   --  Region and Declaration_Pin_Cleanups), and at the same position, the
   --  entity of that scope, or Empty if it is the scope of the object

   Null_Inclusions_Used : Boolean := False;
   --  Set when a null inclusion is processed in the current compilation (in
   --  the main unit or in a unit it depends on): checks that are needed only
   --  for programs that use optional objects are skipped otherwise.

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

   ----------------------------------
   -- Build_Pending_Wrapper_Bodies --
   ----------------------------------

   procedure Build_Pending_Wrapper_Bodies (Typ : Entity_Id) is
      W : Entity_Id := Optional_Wrapper (Typ);

   begin
      --  The wrapper may still be attached to the incomplete view of Typ,
      --  or, for an array type, to its first subtype when Typ is the base
      --  type.

      if No (W) and then Present (Incomplete_View (Typ)) then
         W := Optional_Wrapper (Incomplete_View (Typ));
      end if;

      if No (W) and then First_Subtype (Typ) /= Typ then
         W := Optional_Wrapper (First_Subtype (Typ));
      end if;

      --  A wrapper declared in an ignored Ghost scope is removed with that
      --  scope, together with all its uses, so it gets no bodies.

      if Present (W)
        and then Base_Type (Optional_Designated_Type (W)) = Base_Type (Typ)
        and then not Bodies_Built (W)
        and then not In_Ignored_Ghost_Scope (W)
      then
         Append_Freeze_Actions (Typ, Make_Wrapper_Bodies (W));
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
      Shared : Boolean) return Entity_Id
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
      Ptr_Decl : Node_Id;
      Ptr_Id   : Entity_Id;
      Rel_Decl  : Node_Id;
      Rel_Id    : Entity_Id;
      Saved_Rel : Boolean;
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

      loop
         W_Nam := New_External_Name (Chars (Typ), "NI", Index);
         exit when No (Current_Entity_In_Scope (W_Nam));
         Index := Index + 1;
      end loop;

      Ptr_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'R'));
      W_Id   := Make_Defining_Identifier (Loc, W_Nam);
      Adj_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'A'));
      Fin_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'F'));
      Eq_Id  := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'E'));
      Rel_Id := Make_Defining_Identifier (Loc, New_External_Name (W_Nam, 'D'));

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

      --  The release procedure of a detached block is needed only by the
      --  interference check. The support of the type follows the state of
      --  the check where the wrapper is declared (in the unit of the type,
      --  before its first null inclusion, which is the declaration of the
      --  type for a type with a component of its own optional type), and
      --  not where the type is used: the wrapper has a release procedure
      --  only if the check is not suppressed there; otherwise its Adjust,
      --  Finalize and equality take no pin and detach no block (see Make_
      --  Wrapper_Bodies), and no dereference of its values is pinned, even
      --  in code where the check is not suppressed (Is_Pinnable_Derefe-
      --  rence): the interference with such values is not detected. With
      --  the check suppressed, the wrapper is then the same as without the
      --  interference check.

      Saved_Rel := Interference_Checks_Suppressed (Empty);

      if not Saved_Rel then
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
      end if;

      Set_Optional_Wrapper_Adjust   (W_Id, Adj_Id);
      Set_Optional_Wrapper_Equality (W_Id, Eq_Id);
      Set_Optional_Wrapper_Finalize (W_Id, Fin_Id);

      if Shared then
         Set_Optional_Wrapper (Typ, W_Id);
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
         end if;

      elsif Is_Optional_Wrapper_Access (Typ)
        and then Subp = Optional_Wrapper_Release (Typ)
      then
         return Type_May_Run_User_Code (Designated_Type (Typ), Finalize_Op);

      elsif Is_TSS (Subp, TSS_Deep_Adjust) then
         return Type_May_Run_User_Code (Typ, Copy_Op);

      elsif Is_TSS (Subp, TSS_Deep_Finalize) then
         return Type_May_Run_User_Code (Typ, Finalize_Op);
      end if;

      return True;
   end Call_May_Run_User_Code;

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

            if Is_Optional_Wrapper (Typ) then
               Preanalyze_And_Resolve
                 (Rhs_Copy, Optional_Designated_Type (Typ));
            else
               Preanalyze_And_Resolve (Rhs_Copy, Typ);
            end if;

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
                     or else Type_May_Run_User_Code (Typ, Finalize_Op));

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
                        Error_Msg_Node_2 := Info (I).Formal;
                        Error_Msg_NE
                          ("actual for & is part of an optional object that "
                           & "is (part of) the actual for &",
                           Info (J).Actual, Info (J).Formal);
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

               if Is_Optional_Wrapper (Typ) then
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

         elsif Is_Optional_Wrapper (T1)
           and then not Is_Optional_Wrapper (T2)
           and then Base_Type (Optional_Designated_Type (T1)) = Base_Type (T2)
         then
            return Null_Inclusion;

         elsif Is_Optional_Wrapper (T2)
           and then not Is_Optional_Wrapper (T1)
           and then Base_Type (Optional_Designated_Type (T2)) = Base_Type (T1)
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
              and then Is_Optional_Wrapper (Etype (Formal))
            then
               Error_Msg_N
                 ("user-defined equality on optional objects is not yet "
                  & "supported", Designator);
               return;
            end if;

            Next_Formal (Formal);
         end loop;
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
        and then Has_Dependent_Optional_Dereference (Name (N))
      then
         Error_Msg_N ("cannot rename part of optional object", Name (N));
      end if;
   end Check_Optional_Renaming;

   ------------------------
   -- Check_Wrapped_Type --
   ------------------------

   function Check_Wrapped_Type (Typ : Entity_Id; Loc : Source_Ptr)
     return Boolean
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
      if Is_Optional_Wrapper (Typ) then
         Error ("null inclusion not allowed for subtype that includes null");

      elsif Is_Class_Wide_Type (Typ) then
         Error ("null inclusion is not yet supported for class-wide types");

      elsif Is_Tagged_Type (Typ) then
         Error ("null inclusion is not yet supported for tagged types");

      --  The kind of an incomplete type is known only when it is completed

      elsif Is_Incomplete_Type (Typ) and then No (Full_View (Typ)) then
         return True;

      elsif Is_Task_Type (Typ) then
         Error ("null inclusion is not yet supported for task types");

      elsif Is_Protected_Type (Typ) then
         Error ("null inclusion is not yet supported for protected types");

      elsif Is_Access_Type (Typ) then
         Error ("null inclusion is not yet supported for access types");

      elsif Is_Elementary_Type (Typ) then
         Error ("null inclusion is not yet supported for elementary types");

      elsif Is_Private_Type (Typ) or else Has_Private_Declaration (Typ) then
         Error ("null inclusion is not yet supported for private types");

      elsif Is_Limited_Type (Typ) then
         Error ("null inclusion is not yet supported for limited types");

      elsif not Is_Record_Type (Typ) and then not Is_Array_Type (Typ) then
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
         if Nam = Inner then
            return Dep;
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

      Ignore := Check_Wrapped_Type (Full_T, Sloc (W));
   end Complete_Optional_Wrapper;

   ------------------------------
   -- Declaration_Pin_Cleanups --
   ------------------------------

   function Declaration_Pin_Cleanups (Scop : Entity_Id) return List_Id is
      Elmt   : Elmt_Id;
      Next_E : Elmt_Id;
      Next_S : Elmt_Id;
      Result : List_Id := No_List;
      S_Elmt : Elmt_Id;
      Target : Entity_Id;

   begin
      if No (Declaration_Slots) then
         return No_List;
      end if;

      Elmt   := First_Elmt (Declaration_Slots);
      S_Elmt := First_Elmt (Declaration_Scopes);
      while Present (Elmt) loop
         Next_E := Next_Elmt (Elmt);
         Next_S := Next_Elmt (S_Elmt);

         Target := Node (S_Elmt);

         if No (Target) then
            Target := Scope (Node (Elmt));
         end if;

         if Target = Scop then
            if No (Result) then
               Result := New_List;
            end if;

            Append_List_To (Result,
              Make_Unpin_Statements
                (Node (Elmt), Base_Type (Etype (Node (Elmt)))));
            Remove_Elmt (Declaration_Slots, Elmt);
            Remove_Elmt (Declaration_Scopes, S_Elmt);
         end if;

         Elmt   := Next_E;
         S_Elmt := Next_S;
      end loop;

      return Result;
   end Declaration_Pin_Cleanups;

   --------------------------
   -- Establish_Pin_Region --
   --------------------------

   procedure Establish_Pin_Region (N : Node_Id) is
      function Is_Region_Construct (Nod : Node_Id) return Boolean;
      --  True if Nod is a statement, a declaration or a pragma of a list, or
      --  the condition of an if, elsif, exit or while statement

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
      if not Pins_Enabled
        or else In_Spec_Expression
        or else Inside_A_Generic
        or else not Is_Pinnable_Dereference (N)
      then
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
            end if;

            P := Parent (P);
         end loop;

         --  The construct of the scope must enclose the statement or
         --  declaration (or condition) that contains Ctx. Otherwise a scope
         --  internal to the construct is open (the loop of an iterated
         --  component association or of a quantified expression being
         --  analyzed): the region is then established when the construct
         --  is expanded (the dereference is analyzed again in the code
         --  built for it).

         if No (S_Nd) then
            return;
         end if;
      end if;

      Establish_Transient_Scope (Ctx, Manage_Sec_Stack => False);
   end Establish_Pin_Region;

   ----------------------
   -- Existing_Wrapper --
   ----------------------

   function Existing_Wrapper (Typ : Entity_Id) return Entity_Id is
      W : Entity_Id := Optional_Wrapper (Typ);

   begin
      if No (W) and then Present (Incomplete_View (Typ)) then
         W := Optional_Wrapper (Incomplete_View (Typ));
      end if;

      --  A wrapper declared in a subprogram, block or task body can only be
      --  used while that dynamic scope is active (the wrapper is not used by
      --  name, so its visibility does not matter).

      if Present (W)
        and then not Is_Library_Level_Entity (W)
        and then not In_Open_Scopes (Enclosing_Dynamic_Scope (W))
      then
         return Empty;

      --  A wrapper declared in an ignored Ghost scope is removed with it

      elsif Present (W) and then In_Ignored_Ghost_Scope (W) then
         return Empty;
      end if;

      return W;
   end Existing_Wrapper;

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
         if No_Ctrl_Actions (N) or else No_Finalize_Actions (N) then
            Rewrite (N,
              Assign (Make_Component_Ref (Relocate_Node (Lhs)),
                      Make_Null (Loc)));
         else
            if Pins_Enabled then
               Remove_Side_Effects (Lhs);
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

      --  The target is evaluated twice below

      Remove_Side_Effects (Lhs);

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
         Remove_Side_Effects (Rhs);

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
      --  Generate:
      --    L._p = null

      if Nkind (R) = N_Null then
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

         Value_Eq :=
           Build_Eq_Call
             (Optional_Designated_Type (Etype (L)), Loc,
              Make_Designated_Ref (New_Copy_Tree (L)),
              Make_Designated_Ref (New_Copy_Tree (R)));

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

      elsif Is_Optional_Wrapper (T) then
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

         case Nkind (Nod) is
            when N_Entry_Call_Statement
               | N_Function_Call
               | N_Procedure_Call_Statement
            =>
               Found := Call_May_Run_User_Code (Nod);

            when N_Op =>
               Found := Present (Entity (Nod))
                 and then Ekind (Entity (Nod)) /= E_Operator
                 and then not Is_Intrinsic_Subprogram (Entity (Nod));

            when N_Allocator =>
               Found := Allocator_May_Run_User_Code (Nod);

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

   ---------------------
   -- Is_Fully_Frozen --
   ---------------------

   function Is_Fully_Frozen (Typ : Entity_Id) return Boolean is
      function Frozen (T : Entity_Id) return Boolean is
        (Is_Frozen (T)
          and then (No (Freeze_Node (T)) or else Analyzed (Freeze_Node (T))));
   begin
      return Frozen (Typ) and then Frozen (Base_Type (Typ));
   end Is_Fully_Frozen;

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

      function Checks (Typ : Entity_Id; Ref : Node_Id) return List_Id;
      --  Return the checks of the blocks owned directly by Ref, a name of
      --  type Typ (empty if there are none)

      ------------
      -- Checks --
      ------------

      function Checks (Typ : Entity_Id; Ref : Node_Id) return List_Id is
         Result : constant List_Id := New_List;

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

         U    : constant Entity_Id := Underlying_Type (Typ);
         Decl : Node_Id;

      --  Start of processing for Checks

      begin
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

               if No (E)
                 or else Comes_From_Source (E)
                 or else Ekind (E) not in E_Constant | E_Variable
                 or else Present (Renamed_Object (E))
               then
                  return False;
               end if;

               Decl := Parent (E);

               --  A temporary initialized by a function call, or in which an
               --  aggregate is built

               return Nkind (Decl) = N_Object_Declaration
                 and then (Is_Call (Expression (Decl))
                            or else Present (Last_Aggregate_Assignment (E)));

            when others =>
               return False;
         end case;
      end loop;
   end Is_Fresh_Root;

   ---------------------------
   -- Is_Optional_Aggregate --
   ---------------------------

   function Is_Optional_Aggregate (N : Node_Id) return Boolean is
      Assoc : Node_Id;

   begin
      if Nkind (N) /= N_Aggregate
        or else Present (Expressions (N))
        or else List_Length (Component_Associations (N)) /= 1
      then
         return False;
      end if;

      Assoc := First (Component_Associations (N));

      return Nkind (Assoc) = N_Component_Association
        and then List_Length (Choices (Assoc)) = 1
        and then Nkind (First (Choices (Assoc))) = N_Identifier
        and then Chars (First (Choices (Assoc))) = Wrapper_Component_Name;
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

   -----------------------------------
   -- Is_Optional_Wrapper_Reference --
   -----------------------------------

   function Is_Optional_Wrapper_Reference (N : Node_Id) return Boolean is
   begin
      return Nkind (N) in N_Identifier | N_Expanded_Name
        and then not Comes_From_Source (N)
        and then Present (Entity (N))
        and then Is_Type (Entity (N))
        and then Is_Optional_Wrapper (Entity (N));
   end Is_Optional_Wrapper_Reference;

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
      --      subprogram or a formal package, or if an actual type would be
      --      excluded by the rule above (Ada.Containers, GNAT.Heap_Sort_G,
      --      GNAT.Table with a controlled component...).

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
      --  has neither formal subprograms nor formal packages and every actual
      --  type is safe

      function Subprogram_Is_Safe (Subp : Entity_Id) return Boolean;
      --  True if no formal or result of Subp is of an unsafe type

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
            if Is_Type (Ent) and then Is_Generic_Actual_Type (Ent) then
               if not Type_Is_Safe (Ent) then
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

            elsif Ekind (Ent) in E_Constant | E_Variable
              and then not Type_Is_Safe (Etype (Ent))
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
           and then not In_Internal_Unit (S)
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
      function Is_Captured_Source (E : Entity_Id) return Boolean;
      --  True if E is the temporary built by Capture_Assignment_Source for
      --  the source of the assignment that N replaces:

      --    declare            --  replaces an assignment from the source
      --       ...
      --       E : W := Rhs;
      --    begin
      --       ...
      --       N               --  Lhs := E
      --    end;

      ------------------------
      -- Is_Captured_Source --
      ------------------------

      function Is_Captured_Source (E : Entity_Id) return Boolean is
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

         if Is_Captured_Source (E) then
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

   begin
      --  Errors are posted with Error_Msg rather than Error_Msg_N, so that
      --  no node gets Error_Posted set, which would change the analysis that
      --  follows (the declaration is then analyzed as if there were no null
      --  inclusion).

      --  The wrapper declarations cannot be inserted in a generic template,
      --  and would be duplicated in instances. Inside_A_Generic alone is not
      --  enough: it is also set when the body of a subprogram is analyzed
      --  for front-end inlining (Inline.Build_Body_To_Inline), which must be
      --  processed normally.

      if In_Instance
        or else (Inside_A_Generic
                  and then (Is_Generic_Unit (Current_Scope)
                             or else In_Generic_Scope (Current_Scope)))
      then
         Error_Msg
           ("null inclusion is not yet supported in generic units", Loc);
         return False;

      --  The wrapper is a controlled type, which allocates its value with
      --  the standard storage pool (see Freeze.Freeze_Entity).

      elsif Restriction_Active (No_Finalization) then
         Error_Msg
           ("null inclusion not allowed with restriction No_Finalization",
            Loc);
         return False;

      elsif Restriction_Active (No_Allocators) then
         Error_Msg
           ("null inclusion not allowed with restriction No_Allocators", Loc);
         return False;

      elsif Restriction_Active (No_Implicit_Heap_Allocations) then
         Error_Msg
           ("null inclusion not allowed with restriction "
            & "No_Implicit_Heap_Allocations", Loc);
         return False;

      elsif Restriction_Active (No_Standard_Storage_Pools) then
         Error_Msg
           ("null inclusion not allowed with restriction "
            & "No_Standard_Storage_Pools", Loc);
         return False;

      elsif Present (Default_Pool) and then Nkind (Default_Pool) = N_Null then
         Error_Msg
           ("null inclusion needs heap storage, not allowed with pragma "
            & "Default_Storage_Pool (null)", Loc);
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
      end if;

      if not Check_Wrapped_Type (Typ, Loc) then
         return False;

      --  Constraints (null or Rec (5), null or String (1 .. 3))

      elsif Nkind (Ind) = N_Subtype_Indication then
         Error_Msg
           ("null inclusion of a constrained subtype is not yet supported",
            Loc);
         return False;

      elsif not In_Current_Unit (Typ, Ind) then
         Error_Msg
           ("null inclusion is not yet supported for types declared in "
            & "another unit", Loc);
         return False;

      --  Subtypes other than the first subtype, which may add a constraint

      elsif not Is_Incomplete_Type (Typ) and then not Is_First_Subtype (Typ)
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
   begin
      return
        Make_Attribute_Reference (Sloc (Ptr),
          Prefix         => Make_Explicit_Dereference (Sloc (Ptr), Ptr),
          Attribute_Name => Name_Address);
   end Make_Block_Address;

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
      Typ    : Entity_Id;
      W      : Entity_Id;

   begin
      Null_Inclusions_Used := True;

      if Present (Self_Typ) then
         Typ := Self_Typ;
      else
         Typ := Entity (Ind);
      end if;

      W := Existing_Wrapper (Typ);

      if No (W) then
         Decl := Insertion_Point (Context);
         Scop := Wrapper_Scope (Decl);

         --  The declarations are analyzed in the scope of the declarative
         --  region that contains Decl.

         Pushed := Scop /= Current_Scope;

         if Pushed then
            Push_Scope (Scop);
         end if;

         if Present (Self_Typ) then
            W :=
              Build_Wrapper
                (Typ    => Typ,
                 Desig  => Incomplete_View (Self_Typ),
                 Decl   => Decl,
                 Loc    => Loc,
                 Shared => Shared);
         else
            W :=
              Build_Wrapper
                (Typ    => Typ,
                 Desig  => Typ,
                 Decl   => Decl,
                 Loc    => Loc,
                 Shared => Shared);
         end if;

         --  If the type is already frozen, the bodies are inserted now, in
         --  the Ghost mode of the wrapper. Otherwise they are built when the
         --  type is frozen, see Build_Pending_Wrapper_Bodies (not for a
         --  wrapper that is not shared, which is never frozen in code that
         --  is kept).

         if Expander_Active and then Is_Fully_Frozen (Typ) then
            declare
               Saved_Ghost_Config : constant Ghost_Config_Type :=
                 Ghost_Config;
            begin
               if Shared then
                  Set_Ghost_Mode (Typ);
               end if;

               Insert_List_Before_And_Analyze
                 (Decl, Make_Wrapper_Bodies (W));
               Restore_Ghost_Region (Saved_Ghost_Config);
            end;
         end if;

         if Pushed then
            Pop_Scope;
         end if;
      end if;

      Rewrite (Ind, New_Occurrence_Of (W, Loc));
   end Make_Null_Inclusion;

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
      --  This follows the state of the check where the wrapper has been
      --  declared, which has decided whether it has a release procedure
      --  (see Build_Wrapper), not the state where the bodies are built
      --  (the freeze point of the type).

      function Comp_Ref (Nam : Name_Id := Name_V) return Node_Id;
      --  Build a reference to Nam._p, Nam being the name of a formal of the
      --  generated subprograms (V for Adjust and Finalize, L or R for the
      --  equality function).

      procedure Gen_Child_Pins
        (C_Typ  : Entity_Id;
         Ref    : Node_Id;
         Decls  : List_Id;
         Pins   : List_Id;
         Unpins : List_Id);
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
        (C_Typ  : Entity_Id;
         Ref    : Node_Id;
         Decls  : List_Id;
         Pins   : List_Id;
         Unpins : List_Id)
      is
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
                    (C_Typ  => Etype (Defining_Identifier (Item)),
                     Ref    =>
                       Make_Selected_Component (Loc,
                         Prefix        => New_Copy_Tree (Ref),
                         Selector_Name =>
                           Make_Identifier (Loc,
                             Chars (Defining_Identifier (Item)))),
                     Decls  => Decls,
                     Pins   => Pins,
                     Unpins => Unpins);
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

         --  (Not for a wrapper declared with the check suppressed, whose
         --  blocks are never detached: see Build_Wrapper.)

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
         U      : constant Entity_Id := Underlying_Type (C_Typ);
         Result : constant List_Id   := New_List;

         procedure Component_List_Pins (CL : Node_Id; Stmts : List_Id);
         --  Append to Stmts the group pins of the components of record
         --  component list CL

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
                    Gen_Group_Pins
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

         Decl : Node_Id;

      --  Start of processing for Gen_Group_Pins

      begin
         if No (U) then
            null;

         --  Generate:
         --    if Ref._p /= null then
         --       Pin_Group (Ref._p.all'Address);
         --    end if;

         elsif Is_Optional_Wrapper (U) then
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
                    Parameter_Associations => New_List (
                      Make_Block_Address
                        (Make_Selected_Component (Loc,
                           Prefix        => New_Copy_Tree (Ref),
                           Selector_Name =>
                             Make_Identifier
                               (Loc, Wrapper_Component_Name))))))));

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

               Stmts := Gen_Group_Pins (Component_Type (U), Elm);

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
              (C_Typ  => Typ,
               Ref    =>
                 Make_Explicit_Dereference (Loc,
                   Prefix => New_Occurrence_Of (Src, Loc)),
               Decls  => Pin_Decls,
               Pins   => Pins,
               Unpins => Unpins);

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
      --  array type.

      if Is_Record_Type (Typ) then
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

      return Bodies;
   end Make_Wrapper_Bodies;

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
      function Wrapper_Of (T : Entity_Id) return Entity_Id;
      --  The optional wrapper of record or array type T, if there is one
      --  that can be used here, otherwise Empty

      ----------------
      -- Wrapper_Of --
      ----------------

      function Wrapper_Of (T : Entity_Id) return Entity_Id is
      begin
         if (Is_Record_Type (T) or else Is_Array_Type (T))
           and then not Is_Optional_Wrapper (T)
         then
            return Existing_Wrapper (First_Subtype (T));
         end if;

         return Empty;
      end Wrapper_Of;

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
         if T2 = Any_Composite then
            return T2;
         else
            return Wrapper_Of (T2);
         end if;

      elsif T2 = Universal_Access then
         if T1 = Any_Composite then
            return T1;
         else
            return Wrapper_Of (T1);
         end if;
      end if;

      return Empty;
   end Optional_Conditional_Type;

   ----------------------------
   -- Optional_Conversion_OK --
   ----------------------------

   function Optional_Conversion_OK (Typ : Entity_Id; N : Node_Id)
     return Boolean
   is
      I  : Interp_Index;
      It : Interp;

   begin
      --  The implicit allocation of a copy is not a variable, it cannot be
      --  the actual of an out or in out parameter.

      if Present (Typ)
        and then Is_Optional_Wrapper (Typ)
        and then Is_Actual_Out_Or_In_Out_Parameter (N)
      then
         return False;

      --  An aggregate whose expected type is not a wrapper type is never
      --  converted: it is an aggregate of that type (an aggregate expected
      --  as a wrapper is handled by Resolve_Optional_Conversion).

      elsif Nkind (N) in N_Aggregate
                       | N_Delta_Aggregate
                       | N_Extension_Aggregate
        and then not Is_Optional_Wrapper (Typ)
      then
         return False;

      elsif not Is_Overloaded (N) then
         return Optional_Types_Compatible (Typ, Etype (N));

      --  If N is overloaded and a wrapper is expected, the interpretation
      --  is chosen when the qualified expression T'(N) is resolved (see
      --  Resolve_Optional_Conversion).

      elsif Present (Typ) and then Is_Optional_Wrapper (Typ) then
         Get_First_Interp (N, I, It);
         while Present (It.Typ) loop
            if Optional_Types_Compatible (Typ, It.Typ) then
               return True;
            end if;

            Get_Next_Interp (I, It);
         end loop;
      end if;

      return False;
   end Optional_Conversion_OK;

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

   ---------------------------
   -- Optional_Objects_Used --
   ---------------------------

   function Optional_Objects_Used return Boolean is
   begin
      return Null_Inclusions_Used;
   end Optional_Objects_Used;

   --------------------------------
   -- Optional_Rewritten_Operand --
   --------------------------------

   function Optional_Rewritten_Operand (N : Node_Id) return Node_Id is
      Alloc : Node_Id;

   begin
      if not Null_Inclusions_Used or else No (N) then
         return Empty;

      --  E._p.all

      elsif Is_Optional_Dereference (N) then
         return Prefix (Prefix (N));

      --  (_p => new T'(E))

      elsif Is_Optional_Aggregate (N) then
         Alloc := Expression (First (Component_Associations (N)));

         if Nkind (Alloc) = N_Allocator
           and then Nkind (Expression (Alloc)) = N_Qualified_Expression
         then
            return Expression (Expression (Alloc));
         end if;
      end if;

      return Empty;
   end Optional_Rewritten_Operand;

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

      elsif Is_Optional_Wrapper (Typ) then
         return not Is_Optional_Wrapper (Actual)
           and then Covers (Optional_Designated_Type (Typ), Actual);

      elsif Is_Optional_Wrapper (Actual) then
         return Covers (Typ, Optional_Designated_Type (Actual));

      else
         return False;
      end if;
   end Optional_Types_Compatible;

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
      Pin : List_Id;

   begin
      --  Generate:
      --    (do
      --        Tmp : constant TNIR := P;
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

      --  The access check of the dereference is made again here: the check
      --  made before (in the actions of the region) may have been followed
      --  by a call that released the value. Generate:
      --    [constraint_error when Tmp = null "access check failed"]

      if not Access_Checks_Suppressed (Ptr) then
         Prepend_To (Pin,
           Make_Raise_Constraint_Error (Loc,
             Condition =>
               Make_Op_Eq (Loc,
                 Left_Opnd  => New_Occurrence_Of (Tmp, Loc),
                 Right_Opnd => Make_Null (Loc)),
             Reason    => CE_Access_Check_Failed));
      end if;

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

      Prepend_To (Pin,
        Make_Object_Declaration (Loc,
          Defining_Identifier => Tmp,
          Constant_Present    => True,
          Object_Definition   => New_Occurrence_Of (Ptr, Loc),
          Expression          => Relocate_Node (P)));

      Rewrite (P,
        Make_Expression_With_Actions (Loc,
          Actions    => Pin,
          Expression => New_Occurrence_Of (Tmp, Loc)));

      Analyze_And_Resolve (P, Ptr, Suppress => All_Checks);
   end Pin_Dereference;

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

   ----------------------------
   -- Process_Null_Inclusion --
   ----------------------------

   procedure Process_Null_Inclusion (Ind : Node_Id; Context : Node_Id) is
   begin
      if Is_Optional_Wrapper_Reference (Ind) then
         null;

      --  A copy of such a reference whose entity has been reset for a new
      --  analysis (Copy_Separate_Tree, for example of the profile of an
      --  access-to-subprogram parameter): it denotes the wrapper by name.

      elsif Nkind (Ind) in N_Identifier | N_Expanded_Name
        and then not Comes_From_Source (Ind)
        and then No (Entity (Ind))
      then
         Find_Type (Ind);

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
      --  The number of such calls, and the first one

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

      function In_Sequenced_Operand (D : Node_Id) return Boolean;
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

      --  Elision E5. The references derived from D (the pointer, the
      --  address of a part) are used only for the evaluation of L, whose
      --  value is a copy: they die when the value of L is computed, and no
      --  user code runs while they live (there is no such call in L, and
      --  the calls of the rest of the construct come after L). Unlike the
      --  operands of an operator, evaluated in an arbitrary order (where
      --  the back end may compute an address before a call and read it
      --  after the call, see Is_Read_By_Value), the rest of the construct
      --  depends on the value of L, so no read of L can be moved after it.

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

      procedure Hoist_Pin (D : Node_Id; Slot : Entity_Id);
      --  Evaluate the pointer of dereference D (reached more than once, see
      --  Reached_Twice) and pin the block it designates in the actions
      --  before the construct, and replace it with the pointer

      procedure Pin_All (L : Elist_Id);
      --  Declare the slots of the dereferences of L, rewrite them so that
      --  they pin their blocks, and arrange for the pins to be removed at the
      --  end of the region.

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

      function In_Sequenced_Operand (D : Node_Id) return Boolean is
         Child : Node_Id := D;
         Par   : Node_Id;

      begin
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

         if not Access_Checks_Suppressed (Ptr) then
            Prepend_To (Stmts,
              Make_Raise_Constraint_Error (Loc,
                Condition =>
                  Make_Op_Eq (Loc,
                    Left_Opnd  => New_Occurrence_Of (Tmp, Loc),
                    Right_Opnd => Make_Null (Loc)),
                Reason    => CE_Access_Check_Failed));
         end if;

         Stmts := New_List (
           Make_If_Statement (Loc,
             Condition       =>
               Make_Op_Ne (Loc,
                 Left_Opnd  => New_Occurrence_Of (Tmp, Loc),
                 Right_Opnd => New_Occurrence_Of (Slot, Loc)),
             Then_Statements => Stmts));

         Prepend_To (Stmts,
           Make_Object_Declaration (Loc,
             Defining_Identifier => Tmp,
             Constant_Present    => True,
             Object_Definition   => New_Occurrence_Of (Ptr, Loc),
             Expression          => Relocate_Node (P)));

         Rewrite (P, New_Occurrence_Of (Tmp, Loc));

         Scope_Suppress.Suppress := (others => True);
         Store_Before_Actions_In_Scope (Stmts);
         Scope_Suppress := Svg;

         Analyze (P, Suppress => All_Checks);
      end Hoist_Pin;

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
         Unpinned : Elist_Id := New_Elmt_List;
         Unpins   : List_Id;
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
               Insert_Before (First (List_Containing (N)), Slot_Dcl);
               Append_New_Elmt (Slot, Declaration_Slots);
               Append_New_Elmt (Empty, Declaration_Scopes);

            elsif Outer then
               if No (Declarations (Encl)) then
                  Set_Declarations (Encl, New_List);
               end if;

               Prepend_To (Declarations (Encl), Slot_Dcl);
               Append_New_Elmt (Slot, Declaration_Slots);
               Append_New_Elmt (Encl_Id, Declaration_Scopes);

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
               else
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
         end;

         --  For a declaration, the pins are removed after it (and, if it is
         --  left by an exception, by the cleanup of the enclosing scope, see
         --  above). Otherwise they are removed by the cleanup of the
         --  transient block, before the finalization of its transient
         --  objects. The statements are analyzed with all checks suppressed.

         declare
            Svg : constant Suppress_Record := Scope_Suppress;
         begin
            Scope_Suppress.Suppress := (others => True);

            if Is_Decl then
               Store_After_Actions_In_Scope (Unpins);
            else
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
            when N_Explicit_Dereference =>
               if Body_Depth = 0 and then Is_Pinnable_Dereference (Nod) then
                  Append_New_Elmt (Nod, Derefs);
               end if;

            when N_Entry_Call_Statement
               | N_Function_Call
               | N_Procedure_Call_Statement
            =>
               if Call_May_Run_User_Code (Nod) then
                  Note_Call (Nod);
               end if;

            --  A user-defined operator that has not been rewritten as a call

            when N_Op =>
               if Present (Entity (Nod))
                 and then Ekind (Entity (Nod)) /= E_Operator
                 and then not Is_Intrinsic_Subprogram (Entity (Nod))
               then
                  Note_Call (Nod);
               end if;

            --  An allocator with a user-defined storage pool

            when N_Allocator =>
               if Allocator_May_Run_User_Code (Nod) then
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
         Next_E          : Elmt_Id;

      begin
         Elmt := First_Elmt (Derefs);
         while Present (Elmt) loop
            Next_E := Next_Elmt (Elmt);
            D      := Node (Elmt);

            if (User_Calls = 1
                 and then (Is_Read_By_Value (D, The_Call)
                            or else In_Copy_In (D)))
              or else In_Null_Check (D)
              or else Is_Fresh_Root (D)
              or else In_Sequenced_Operand (D)
            then
               Remove_Elmt (Derefs, Elmt);

            elsif not In_Fact_Action (D) then
               All_Uses_Elided := False;
            end if;

            Elmt := Next_E;
         end loop;

         if All_Uses_Elided then
            return;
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

   ---------------------------------
   -- Resolve_Optional_Conversion --
   ---------------------------------

   procedure Resolve_Optional_Conversion (N : Node_Id; Typ : Entity_Id) is
      Loc  : constant Source_Ptr := Sloc (N);
      Expr : Node_Id;

   begin
      --  The dependent expressions of a conditional expression are converted
      --  individually (they may be null, values of the designated type and
      --  optional objects): the conditional expression is resolved with the
      --  expected type, which is applied to each of them.

      if Nkind (N) in N_Case_Expression | N_If_Expression then
         Set_Is_Overloaded (N, False);
         Set_Etype (N, Typ);
         Resolve (N, Typ);
         return;
      end if;

      --  The type of a delta aggregate is that of its base expression, which
      --  is a wrapper (X with delta ...) when the aggregate is expected to be
      --  of the wrapper type: it is an aggregate of the designated type,
      --  whose base is the designated value.

      if Nkind (N) = N_Delta_Aggregate
        and then Is_Optional_Wrapper (Etype (Expression (N)))
      then
         Rewrite (Expression (N),
           Make_Designated_Ref (Relocate_Node (Expression (N))));
         Analyze (Expression (N));
         Set_Etype (N, Etype (Expression (N)));
      end if;

      Expr := Relocate_Node (N);

      --  Generate:
      --    (_p => new T'(N))

      if Is_Optional_Wrapper (Typ) then
         Rewrite (N,
           Make_Aggregate (Loc,
             Component_Associations => New_List (
               Make_Component_Association (Loc,
                 Choices    => New_List (
                   Make_Identifier (Loc, Wrapper_Component_Name)),
                 Expression =>
                   Make_Allocator (Loc,
                     Expression =>
                       Make_Qualified_Expression (Loc,
                         Subtype_Mark =>
                           New_Occurrence_Of
                             (Optional_Designated_Type (Typ), Loc),
                         Expression   => Expr))))));

      --  Generate:
      --    N._p.all

      else
         Rewrite (N, Make_Designated_Ref (Expr));
      end if;

      Analyze_And_Resolve (N, Typ);
   end Resolve_Optional_Conversion;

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
      Rewrite (P, Make_Designated_Ref (Relocate_Node (P)));
      Analyze (P);
      Establish_Pin_Region (P);
   end Rewrite_Optional_Prefix;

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
         end if;

         U := Underlying_Type (T);

         if No (U) then
            return True;
         end if;

         U := Base_Type (U);

         if Is_Elementary_Type (U) then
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

end Optional_Objects;
