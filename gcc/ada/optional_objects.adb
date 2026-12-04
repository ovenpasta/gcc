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
with Einfo.Entities; use Einfo.Entities;
with Einfo.Utils;    use Einfo.Utils;
with Errout;         use Errout;
with Exp_Ch4;        use Exp_Ch4;
with Exp_Ch7;        use Exp_Ch7;
with Exp_Util;       use Exp_Util;
with Ghost;          use Ghost;
with Lib;            use Lib;
with Namet;          use Namet;
with Nlists;         use Nlists;
with Nmake;          use Nmake;
with Opt;            use Opt;
with Restrict;       use Restrict;
with Rident;         use Rident;
with Rtsfind;        use Rtsfind;
with Sem;            use Sem;
with Sem_Aux;        use Sem_Aux;
with Sem_Ch8;        use Sem_Ch8;
with Sem_Res;        use Sem_Res;
with Sem_Type;       use Sem_Type;
with Sem_Util;       use Sem_Util;
with Sinfo.Nodes;    use Sinfo.Nodes;
with Sinfo.Utils;    use Sinfo.Utils;
with Snames;         use Snames;
with Stand;          use Stand;
with Tbuild;         use Tbuild;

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

   Component_Name : Name_Id := No_Name;
   --  Cache for Wrapper_Component_Name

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

      --  Generate:
      --    TNIE (L, R)

      else
         Rewrite (N,
           Make_Optional_Equality_Call
             (Etype (L), Relocate_Node (L), Relocate_Node (R)));
      end if;

      Analyze_And_Resolve (N, Typ);
   end Expand_Optional_Equality;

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

   ----------------------------
   -- Is_Statement_Temporary --
   ----------------------------

   function Is_Statement_Temporary (Obj : Node_Id; N : Node_Id)
     return Boolean
   is
      Decl : Node_Id;
      E    : Entity_Id;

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

      --  Temporary in which an aggregate is built

      elsif Is_Entity_Name (Obj) then
         E := Entity (Obj);

         if Ekind (E) /= E_Variable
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

   --------------------------
   -- Optional_Access_Type --
   --------------------------

   function Optional_Access_Type (W : Entity_Id) return Entity_Id is
   begin
      return Etype (First_Component (Base_Type (W)));
   end Optional_Access_Type;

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

   ------------------------------
   -- Optional_Designated_Type --
   ------------------------------

   function Optional_Designated_Type (W : Entity_Id) return Entity_Id is
   begin
      return Designated_Type (Optional_Access_Type (W));
   end Optional_Designated_Type;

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

   ---------------------------------
   -- Resolve_Optional_Conversion --
   ---------------------------------

   procedure Resolve_Optional_Conversion (N : Node_Id; Typ : Entity_Id) is
      Loc  : constant Source_Ptr := Sloc (N);
      Expr : Node_Id;

   begin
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

      if Nkind (Par) in N_Op_Eq | N_Op_Ne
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
