library IEEE;
use IEEE.std_logic_1164.all;  
use IEEE.numeric_std.all; 
use STD.textio.all;

use work.pGTE.all;

entity gte_mac123 is
   port 
   (
      clk2x          : in  std_logic;
      MACreq         : in  tMAC123req;
      mac_result     : out signed(31 downto 0);
      mac_writeback  : out std_logic := '0';
      ir_result      : out signed(15 downto 0);
      ir_writeback   : out std_logic := '0';
      macLast        : out signed(44 downto 0);
      macShifted     : out signed(31 downto 0);
      flagMacUF      : out std_logic;
      flagMacOF      : out std_logic;
      flagIR         : out std_logic
   );
end entity;

architecture arch of gte_mac123 is
   
   constant MINVAL      : signed(44 downto 0) := '1' & x"80000000000";
   constant MAXVAL      : signed(44 downto 0) := '0' & x"7FFFFFFFFFF";
   
   signal macResult_1   : signed(44 downto 0) := (others => '0');
   signal saveShifted_1 : std_logic := '0';
   
   signal checkOvf      : std_logic := '0';
   
   signal IRshift_1     : std_logic; 
   signal IRshiftFlag_1 : std_logic; 
   signal satIR_1       : std_logic; 
   signal satIRFlag_1   : std_logic; 

begin 

   macShifted <= macResult_1(43 downto 12);
   mac_result <= macResult_1(43 downto 12) when (saveShifted_1 = '1') else macResult_1(31 downto 0);

   flagMacUF <= '1' when (checkOvf = '1' and macResult_1 < MINVAL) else '0';
   flagMacOF <= '1' when (checkOvf = '1' and macResult_1 > MAXVAL) else '0';

   process (clk2x)
      variable prod16    : signed(31 downto 0);
      variable opB       : signed(44 downto 0);
      variable a32       : unsigned(31 downto 0);
      variable cin33     : unsigned(32 downto 0);
      variable lo33      : unsigned(32 downto 0);
      variable b_hi      : unsigned(12 downto 0);
      variable b_hi_inc  : unsigned(12 downto 0);
      variable b_hi_dec  : unsigned(12 downto 0);
      variable hi13      : unsigned(12 downto 0);
      variable a_hi_bit  : std_logic;
      variable macResult : signed(44 downto 0);
   begin
      if rising_edge(clk2x) then
      
         mac_writeback  <= '0';
         ir_writeback   <= '0';
         checkOvf       <= '0';
         
         if (MACreq.trigger = '1') then
            macLast <= macResult_1;
         
            if (MACreq.useResult = '1') then
               opB := resize(macResult_1(43 downto 0), 45);
            else
               opB := MACreq.add;
            end if;

            if (MACreq.swap = '1' and MACreq.useResult = '1') then
               macResult := MACreq.add - opB;
            else
               -- Precompute upper 13-bit carry-select candidates independently of DSP prod16
               b_hi     := unsigned(std_logic_vector(opB(44 downto 32)));
               b_hi_inc := b_hi + 1;
               b_hi_dec := b_hi - 1;

               prod16 := MACreq.mul1 * MACreq.mul2;
               if (MACreq.sub = '1') then
                  a32      := unsigned(not std_logic_vector(prod16));
                  a_hi_bit := not prod16(31);
                  cin33    := to_unsigned(1, 33);
               else
                  a32      := unsigned(std_logic_vector(prod16));
                  a_hi_bit := prod16(31);
                  cin33    := to_unsigned(0, 33);
               end if;

               lo33 := ('0' & unsigned(std_logic_vector(opB(31 downto 0)))) + ('0' & a32) + cin33;

               if (a_hi_bit = '0' and lo33(32) = '1') then
                  hi13 := b_hi_inc;
               elsif (a_hi_bit = '1' and lo33(32) = '0') then
                  hi13 := b_hi_dec;
               else
                  hi13 := b_hi;
               end if;

               macResult := signed(std_logic_vector(hi13) & std_logic_vector(lo33(31 downto 0)));
            end if;
            
            macResult_1   <= macResult(44 downto 0);
            saveShifted_1 <= MACreq.saveShifted;
            mac_writeback <= '1';
            checkOvf      <= '1';
            
            if (MACreq.useIR) then
               ir_writeback <= '1';
            end if;
            
            IRshift_1     <= MACreq.IRshift;  
            IRshiftFlag_1 <= MACreq.IRshiftFlag;  
            satIR_1       <= MACreq.satIR;    
            satIRFlag_1   <= MACreq.satIRFlag;
            
         end if;
         
      end if;
   end process;
   
   process (macResult_1, ir_writeback, IRshift_1, IRshiftFlag_1, satIR_1, satIRFlag_1)
      variable IRresult  : signed(31 downto 0);
   begin
   
      flagIR    <= '0';
      ir_result <= (others => '0');
      
      if (ir_writeback = '1') then
         -- result
         IRresult := macResult_1(31 downto 0);
         if (IRshift_1 = '1') then
            IRresult := macResult_1(43 downto 12);
         end if;
         
         ir_result    <= IRresult(15 downto 0);
         if (satIR_1 = '1' and IRresult < 0) then
            ir_result <= (others => '0');
         elsif (satIR_1 = '0' and IRresult < -32768) then
            ir_result <= x"8000";
         elsif (IRresult > 16#7FFF#) then
            ir_result <= x"7FFF";
         end if;
         
         -- flags
         IRresult := macResult_1(31 downto 0);
         if (IRshiftFlag_1 = '1') then
            IRresult := macResult_1(43 downto 12);
         end if;
         
         if (satIRFlag_1 = '1' and IRresult < 0) then
            flagIR <= '1';
         elsif (satIRFlag_1 = '0' and IRresult < -32768) then
            flagIR <= '1';
         elsif (IRresult > 16#7FFF#) then
            flagIR <= '1';
         end if;
      end if;
         
   end process;

end architecture;





