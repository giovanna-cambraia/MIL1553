--  project:  MIL1553
--  realizes: LLR-1553-WORD-006, LLR-1553-WORD-007

--  proof status: written to be proved with GNATprove, NOT yet run (the author's environment has no GNAT); the loop invariants restate the ghost layout of the
--  spec; expect to tune them on the first proof run

package body Manchester
  with SPARK_Mode => On
is

   --  packed-symbol access (file-local: an implementation detail of the layout)
   --  implements: LLR-1553-WORD-007 (helper)
   function Get_Symbol (S : Symbols; I : Symbol_Index) return Natural
   with Global => null,
        Post   => Get_Symbol'Result = Symbol_At (S, I)
   is
   begin
      return Natural ((S (I / 8) / (Byte (2) ** (7 - (I mod 8)))) mod 2);
   end Get_Symbol;

   --  implements: LLR-1553-WORD-006 (helper)
   procedure Set_Symbol (S : in out Symbols; I : Symbol_Index; Value : Natural)
   with Global => null,
        Pre    => Value <= 1,
        Post   => Symbol_At (S, I) = Value
                  and then (for all J in Symbol_Index =>
                              (if J /= I then Symbol_At (S, J) = Symbol_At (S'Old, J)))
   is
      Mask : constant Byte := Byte (2) ** (7 - (I mod 8));
   begin
      if Value = 1 then
         S (I / 8) := S (I / 8) or Mask;
      else
         S (I / 8) := S (I / 8) and (not Mask);
      end if;
   end Set_Symbol;

   --  implements: LLR-1553-WORD-006
   procedure Encode_Word
     (Sync    : Sync_Kind;
      Field   : Data_Word;
      Parity  : Crc_Parity.Parity_Bit;
      Result  : out Symbols;
      Success : out Boolean)
   is
   begin
      Result := Zero_Symbols;               --  always fully written

      if Sync = Invalid then
         Success := False;
         return;
      end if;

      Success := True;

      --  symbols 0 .. 5: the sync pattern
      for I in 0 .. Sync_Symbol_Count - 1 loop
         Set_Symbol
           (Result, I,
            (if Sync = Command_Status then (if I < 3 then 1 else 0)
             else                          (if I < 3 then 0 else 1)));
         pragma Loop_Invariant
           (for all J in Symbol_Index =>
              (if J <= I then Symbol_At (Result, J) = Expected_Symbol (Sync, Field, Parity, J)));
      end loop;

      --  symbols 6 .. 39: 17 bit cells, field MSB first then parity; a one is the pair 1 0, a zero is 0 1
      for N in Cell_Index loop
         declare
            Bit_Value : constant Natural :=
              (if N < 16 then Natural ((Field / (2 ** (15 - N))) mod 2) else Parity);
         begin
            Set_Symbol (Result, Sync_Symbol_Count + 2 * N,     Bit_Value);
            Set_Symbol (Result, Sync_Symbol_Count + 2 * N + 1, 1 - Bit_Value);
         end;
         pragma Loop_Invariant
           (for all J in Symbol_Index =>
              (if J <= Sync_Symbol_Count + 2 * N + 1 then
                 Symbol_At (Result, J) = Expected_Symbol (Sync, Field, Parity, J)));
      end loop;
   end Encode_Word;

   --  implements: LLR-1553-WORD-007
   procedure Decode_Word
     (In_Symbols : Symbols;
      Sync       : out Sync_Kind;
      Field      : out Data_Word;
      Parity     : out Crc_Parity.Parity_Bit;
      Violation  : out Boolean;
      Success    : out Boolean)
   is
      CS_Match   : Boolean := True;
      Data_Match : Boolean := True;
   begin
      --  sync: exact pattern match
      for I in 0 .. Sync_Symbol_Count - 1 loop
         if Get_Symbol (In_Symbols, I) /= (if I < 3 then 1 else 0) then
            CS_Match := False;
         end if;
         if Get_Symbol (In_Symbols, I) /= (if I < 3 then 0 else 1) then
            Data_Match := False;
         end if;
         pragma Loop_Invariant
           (CS_Match = (for all J in 0 .. I => Symbol_At (In_Symbols, J) = (if J < 3 then 1 else 0)));
         pragma Loop_Invariant
           (Data_Match = (for all J in 0 .. I => Symbol_At (In_Symbols, J) = (if J < 3 then 0 else 1)));
      end loop;

      if CS_Match then
         Sync := Command_Status;
      elsif Data_Match then
         Sync := Data;
      else
         Sync := Invalid;
      end if;

      --  the 17 bit cells. Written for every cell whether or not the sync was good, as the spec says: best effort, meaningful only on Success
      --  read straight, no loop and so no loop invariant: each cell is independent, Field is the sum of its 16 data cells at their bit weights, and the
      --  contract becomes 16 concrete checks the provers can do (a loop made them reason about a variable power inside a quantifier)
      declare
         function Cell (N : Cell_Index) return Natural
         with Post => Cell'Result = Cell_Value (In_Symbols, N)
         is
         begin
            return (if Get_Symbol (In_Symbols, Sync_Symbol_Count + 2 * N) = 1
                       and then Get_Symbol (In_Symbols, Sync_Symbol_Count + 2 * N + 1) = 0
                    then 1 else 0);
         end Cell;

         function Viol (N : Cell_Index) return Boolean
         with Post => Viol'Result = Cell_Violation (In_Symbols, N)
         is
         begin
            return Get_Symbol (In_Symbols, Sync_Symbol_Count + 2 * N)
                   = Get_Symbol (In_Symbols, Sync_Symbol_Count + 2 * N + 1);   --  0 0 or 1 1: no mid-bit transition
         end Viol;
      begin
         Field :=
           Data_Word (Cell (0))  * 2 ** 15 + Data_Word (Cell (1))  * 2 ** 14
           + Data_Word (Cell (2))  * 2 ** 13 + Data_Word (Cell (3))  * 2 ** 12
           + Data_Word (Cell (4))  * 2 ** 11 + Data_Word (Cell (5))  * 2 ** 10
           + Data_Word (Cell (6))  * 2 ** 9  + Data_Word (Cell (7))  * 2 ** 8
           + Data_Word (Cell (8))  * 2 ** 7  + Data_Word (Cell (9))  * 2 ** 6
           + Data_Word (Cell (10)) * 2 ** 5  + Data_Word (Cell (11)) * 2 ** 4
           + Data_Word (Cell (12)) * 2 ** 3  + Data_Word (Cell (13)) * 2 ** 2
           + Data_Word (Cell (14)) * 2 ** 1  + Data_Word (Cell (15));
         Parity := Cell (16);

         Violation :=
           Viol (0) or else Viol (1) or else Viol (2) or else Viol (3) or else Viol (4)
           or else Viol (5) or else Viol (6) or else Viol (7) or else Viol (8) or else Viol (9)
           or else Viol (10) or else Viol (11) or else Viol (12) or else Viol (13)
           or else Viol (14) or else Viol (15) or else Viol (16);

         --  one concrete fact per data cell: the postcondition quantifies over them, the prover gets the 16 cases spelled out
         pragma Assert (Crc_Parity.Bit_Of (Field, 15) = Cell_Value (In_Symbols, 0));
         pragma Assert (Crc_Parity.Bit_Of (Field, 14) = Cell_Value (In_Symbols, 1));
         pragma Assert (Crc_Parity.Bit_Of (Field, 13) = Cell_Value (In_Symbols, 2));
         pragma Assert (Crc_Parity.Bit_Of (Field, 12) = Cell_Value (In_Symbols, 3));
         pragma Assert (Crc_Parity.Bit_Of (Field, 11) = Cell_Value (In_Symbols, 4));
         pragma Assert (Crc_Parity.Bit_Of (Field, 10) = Cell_Value (In_Symbols, 5));
         pragma Assert (Crc_Parity.Bit_Of (Field, 9)  = Cell_Value (In_Symbols, 6));
         pragma Assert (Crc_Parity.Bit_Of (Field, 8)  = Cell_Value (In_Symbols, 7));
         pragma Assert (Crc_Parity.Bit_Of (Field, 7)  = Cell_Value (In_Symbols, 8));
         pragma Assert (Crc_Parity.Bit_Of (Field, 6)  = Cell_Value (In_Symbols, 9));
         pragma Assert (Crc_Parity.Bit_Of (Field, 5)  = Cell_Value (In_Symbols, 10));
         pragma Assert (Crc_Parity.Bit_Of (Field, 4)  = Cell_Value (In_Symbols, 11));
         pragma Assert (Crc_Parity.Bit_Of (Field, 3)  = Cell_Value (In_Symbols, 12));
         pragma Assert (Crc_Parity.Bit_Of (Field, 2)  = Cell_Value (In_Symbols, 13));
         pragma Assert (Crc_Parity.Bit_Of (Field, 1)  = Cell_Value (In_Symbols, 14));
         pragma Assert (Crc_Parity.Bit_Of (Field, 0)  = Cell_Value (In_Symbols, 15));
         pragma Assert (for all N in Cell_Index => Viol (N) = Cell_Violation (In_Symbols, N));
      end;

      Success := Sync /= Invalid and then not Violation;
   end Decode_Word;

end Manchester;