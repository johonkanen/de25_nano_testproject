library ieee;
    use ieee.std_logic_1164.all;

library tennm;
    use tennm.tennm_components.all;

-- The delay line of the high-resolution PWM (docs/plan_hrpwm.md): the block a design partition
-- keeps the same across builds. Everything whose delay matters for a single tap is in here.
--
-- A carry chain of g_taps bits, a launch register to every bit. An idle bit passes the carry on
-- (p = 1), a launched one makes it 1 (p = 0, g = 1), so the chain is the OR of the launch registers.
-- An edge launched at bit k passes the bits k+1 .. g_taps-1 and leaves at the end, whichever k:
-- a higher bit is a shorter delay.
--
-- lead and hold are the coarse levels on fast_clock, rise_select and fall_select one-hot taps taken
-- over with load. sample_clock looks at the line's end and at the marker for the meter.
entity carry_line is
    generic(
        g_taps   : positive := 420;
        g_groups : positive := 21           -- a copy of lead and hold for each LAB of 20 bits
    );
    port(
        fast_clock    : in std_logic;
        sample_clock  : in std_logic;
        load          : in std_logic;
        rise_select   : in std_logic_vector(0 to g_taps - 1);
        fall_select   : in std_logic_vector(0 to g_taps - 1);
        lead          : in std_logic;
        hold          : in std_logic;
        line_end      : out std_logic;
        line_sample   : out std_logic;
        marker_sample : out std_logic
    );
end entity carry_line;

architecture rtl of carry_line is

    constant group_size : positive := g_taps / g_groups;
    signal rise_at, fall_at, launch : std_logic_vector(0 to g_taps - 1) := (others => '0');
    signal leads, holds : std_logic_vector(0 to g_groups - 1) := (others => '0');
    signal marker, line_1, marker_1 : std_logic := '0';
    signal carry : std_logic_vector(0 to g_taps);
    signal end_of_line : std_logic;

    attribute preserve : boolean;
    attribute preserve of rise_at, fall_at, launch, leads, holds, marker, line_1, marker_1 : signal is true;
    -- retiming would move the launch registers off the chain's inputs
    attribute altera_attribute : string;
    attribute altera_attribute of rtl : architecture is "-name ALLOW_REGISTER_RETIMING OFF";

begin

    process(fast_clock)
    begin
        if rising_edge(fast_clock) then
            if load = '1' then
                rise_at <= rise_select;
                fall_at <= fall_select;
            end if;
            leads  <= (others => lead);
            holds  <= (others => hold);
            marker <= lead or hold;
            for k in 0 to g_taps - 1 loop
                launch(k) <= (leads(k / group_size) and rise_at(k)) or (holds(k / group_size) and fall_at(k));
            end loop;
        end if;
    end process;

    carry(0) <= '0';
    chain : for k in 0 to g_taps - 1 generate
        u_bit : tennm_lcell_comb
        generic map(lut_mask => x"00000000AAAA5555", extended_lut => "off", dont_touch => "on")
        port map(dataa => launch(k), cin => carry(k), cout => carry(k + 1));
    end generate;

    -- the carry leaves the chain through one more bit's sum: p = 0, so sumout = cin
    u_last : tennm_lcell_comb
    generic map(lut_mask => x"0000000000000000", extended_lut => "off", dont_touch => "on")
    port map(cin => carry(g_taps), sumout => end_of_line);

    line_end <= end_of_line;

    process(sample_clock)
    begin
        if rising_edge(sample_clock) then
            line_1   <= end_of_line;
            marker_1 <= marker;
        end if;
    end process;
    line_sample   <= line_1;
    marker_sample <= marker_1;

end architecture rtl;
