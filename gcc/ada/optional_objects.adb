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
with Sem_Res;        use Sem_Res;
with Sem_Type;       use Sem_Type;
with Sem_Util;       use Sem_Util;
with Sinfo.Nodes;    use Sinfo.Nodes;
with Sinfo.Utils;    use Sinfo.Utils;
with Snames;         use Snames;
with Stand;          use Stand;
with Tbuild;         use Tbuild;
with Uintp;          use Uintp;

package body Optional_Objects is

   -----------------------
   -- Local Subprograms --
   -----------------------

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
   --  recursively (also when they have been expanded already).

   function Has_Dependent_Optional_Dereference (N : Node_Id) return Boolean;
   --  True if Has_Optional_Dereference holds for one of the expressions that
   --  expression N may denote (see Collect_Dependent_Names).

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

   function Is_Statement_Temporary (Obj : Node_Id; N : Node_Id) return Boolean;
   --  True if Obj is a name denoting an object created during the expansion
   --  of the right-hand side of assignment statement N and finalized by the
   --  transient scope of N: the result object of a controlled function call
   --  (Rnn.all, Rnn being a reference to the result), or the temporary in
   --  which a controlled aggregate is built.

   function Make_Component_Ref (Pref : Node_Id) return Node_Id;
   --  Return the selected component Pref._p, Pref being of a wrapper type

   function Make_Designated_Ref (Pref : Node_Id) return Node_Id;
   --  Return the dereference Pref._p.all, Pref being of a wrapper type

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

   procedure Recheck_Optional_Dereferences (N : Node_Id);
   --  Apply again the access checks of the dereferences of optional objects
   --  in expression N, outermost first: the checks inserted when N was
   --  analyzed or resolved have been followed by actions that may release
   --  or replace these objects.

   Component_Name : Name_Id := No_Name;
   --  Cache for Wrapper_Component_Name

   Null_Inclusions_Used : Boolean := False;
   --  Set when a null inclusion is processed in the current compilation (in
   --  the main unit or in a unit it depends on): checks that are needed only
   --  for programs that use optional objects are skipped otherwise.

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

      Set_Optional_Wrapper_Adjust   (W_Id, Adj_Id);
      Set_Optional_Wrapper_Equality (W_Id, Eq_Id);
      Set_Optional_Wrapper_Finalize (W_Id, Fin_Id);

      if Shared then
         Set_Optional_Wrapper (Typ, W_Id);
      end if;

      Restore_Ghost_Region (Saved_Ghost_Config);
      return W_Id;
   end Build_Wrapper;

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

      Blk      : Node_Id;
      Decls    : List_Id;
      Indic    : Node_Id;
      Lhs_Copy : Node_Id;
      Rhs_Copy : Node_Id;
      Subt     : Entity_Id;
      Tmp      : Entity_Id;
      Typ      : Entity_Id;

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

      elsif not Has_Optional_Dereference (Lhs_Copy) then
         return False;
      end if;

      Rhs_Copy := New_Copy_Tree (Rhs);
      Set_Parent (Rhs_Copy, N);
      Preanalyze_Without_Errors (Rhs_Copy);

      if Has_No_Side_Effects (Rhs_Copy) then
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

      if not Is_Optional_Wrapper (Typ)
        and then not Is_Elementary_Type (Typ)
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
      --  an elementary type, whose value is read before the call.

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
      --  Nothing to do unless an actual goes through the dereference of an
      --  optional object.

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
               Info (Count).By_Copy  :=
                 Ekind (F) = E_In_Parameter
                   and then Is_Elementary_Type (Etype (F));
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
      --  optional wrapper type.

      function May_Fit_In_Address (T : Entity_Id) return Boolean;
      --  T has an optional part. False if T is known to be larger than an
      --  address: a record type without discriminants with two components
      --  that are elementary or have an optional part, one of which has an
      --  optional part, or a constrained array type with at least two
      --  components.

      -----------------------
      -- Has_Optional_Part --
      -----------------------

      function Has_Optional_Part (T : Entity_Id) return Boolean is
         U    : constant Entity_Id := Underlying_Type (T);
         Comp : Entity_Id;

      begin
         if No (U) then
            return False;

         elsif Is_Optional_Wrapper (U) then
            return True;

         elsif Is_Array_Type (U) then
            return Has_Optional_Part (Component_Type (U));

         elsif Is_Record_Type (U) then
            Comp := First_Component (U);
            while Present (Comp) loop
               if Has_Optional_Part (Etype (Comp)) then
                  return True;
               end if;

               Next_Component (Comp);
            end loop;
         end if;

         return False;
      end Has_Optional_Part;

      ------------------------
      -- May_Fit_In_Address --
      ------------------------

      function May_Fit_In_Address (T : Entity_Id) return Boolean is
         U     : constant Entity_Id := Underlying_Type (T);
         Comp  : Entity_Id;
         Count : Nat := 0;
         Indx  : Node_Id;
         Len   : Uint := Uint_1;

      begin
         if Is_Record_Type (U)
           and then not Is_Optional_Wrapper (U)
           and then not Has_Discriminants (U)
         then
            Comp := First_Component (U);
            while Present (Comp) loop
               if Is_Elementary_Type (Etype (Comp))
                 or else Has_Optional_Part (Etype (Comp))
               then
                  Count := Count + 1;
               end if;

               Next_Component (Comp);
            end loop;

            return Count < 2;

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

            return Len < 2;
         end if;

         return True;
      end May_Fit_In_Address;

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

            if Present (Act)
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
      Alt : Node_Id;
      P   : Node_Id := N;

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

      if Nkind (Rhs) = N_Null then
         if No_Ctrl_Actions (N) or else No_Finalize_Actions (N) then
            Rewrite (N,
              Assign (Make_Component_Ref (Relocate_Node (Lhs)),
                      Make_Null (Loc)));
         else
            Rewrite (N,
              Make_Procedure_Call_Statement (Loc,
                Name                   =>
                  New_Occurrence_Of (Optional_Wrapper_Finalize (W), Loc),
                Parameter_Associations => New_List (Relocate_Node (Lhs))));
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

      return Has_Optional_Dereference (A)
        and then (Ekind (F) /= E_In_Parameter
                   or else not Is_Elementary_Type (Etype (F)));
   end Is_Risky_Actual;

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

   -------------------------
   -- Make_Wrapper_Bodies --
   -------------------------

   function Make_Wrapper_Bodies (W : Entity_Id) return List_Id is
      Loc    : constant Source_Ptr := Sloc (W);
      Adj_Id : constant Entity_Id  := Optional_Wrapper_Adjust (W);
      Comp   : constant Entity_Id  := First_Component (W);
      Fin_Id : constant Entity_Id  := Optional_Wrapper_Finalize (W);
      Ptr    : constant Entity_Id  := Optional_Access_Type (W);
      Typ    : constant Entity_Id  := Optional_Designated_Type (W);

      function Comp_Ref (Nam : Name_Id := Name_V) return Node_Id;
      --  Build a reference to Nam._p, Nam being the name of a formal of the
      --  generated subprograms (V for Adjust and Finalize, L or R for the
      --  equality function).

      function Make_Body
        (Proc_Id : Entity_Id;
         Decls   : List_Id;
         Stmts   : List_Id) return Node_Id;
      --  Build the body of subprogram Proc_Id and link it with its spec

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

      --  Local variables

      Eq_Id      : constant Entity_Id := Optional_Wrapper_Equality (W);
      Bodies     : constant List_Id   := New_List;
      Eq_Expr    : Node_Id := Empty;
      Fin_Call   : Node_Id;
      Free_Stmt  : Node_Id;
      Obj_Ref    : Node_Id;
      Old_Ptr    : constant Entity_Id := Make_Temporary (Loc, 'P');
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

      Append_To (Bodies,
        Make_Body (Adj_Id,
          Decls => New_List (
            Make_Object_Declaration (Loc,
              Defining_Identifier => Src,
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
                  Left_Opnd  => New_Occurrence_Of (Src, Loc),
                  Right_Opnd => Make_Null (Loc)),
              Then_Statements => New_List (
                Make_Assignment_Statement (Loc,
                  Name       => Comp_Ref,
                  Expression =>
                    Make_Allocator (Loc,
                      Expression =>
                        Make_Qualified_Expression (Loc,
                          Subtype_Mark => New_Occurrence_Of (Typ, Loc),
                          Expression   =>
                            Make_Explicit_Dereference (Loc,
                              Prefix => New_Occurrence_Of (Src, Loc))))))))));

      --  Generate:
      --    procedure TNIF (V : in out TNI) is
      --       Old : constant TNIR := V._p;
      --    begin
      --       V._p := null;
      --       if Old /= null then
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

      Free_Stmt :=
        Make_Free_Statement (Loc,
          Expression => New_Occurrence_Of (Old_Ptr, Loc));
      Append_To (Then_Stmts, Free_Stmt);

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
                      Right_Opnd => Comp_Ref (Name_R))))),
            Make_Simple_Return_Statement (Loc,
              Expression => Eq_Expr))));

      return Bodies;
   end Make_Wrapper_Bodies;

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
