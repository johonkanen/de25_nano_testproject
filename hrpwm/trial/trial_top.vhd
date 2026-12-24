library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

-- Trial of carry_line without the HPS (docs/plan_hrpwm.md, phases 1 and 2): two equal lines, their
-- taps from shift registers, and g_filler bits of other logic to move the fitter's result about.
-- For the fitter and the timing analyser only: the clocks come straight from the pins.
entity trial_top is
    generic(
        g_taps   : positive := 420;
        g_filler : natural  := 0
    );
    port(
        fast_clock   : in std_logic;
        sample_clock : in std_logic;
        serial_in    : in std_logic;
        load         : in std_logic;
        lead         : in std_logic;
        hold         : in std_logic;
        reference    : out std_logic;
        line_a       : out std_logic;
        line_b       : out std_logic;
        observe      : out std_logic
    );
end entity trial_top;

architecture rtl of trial_top is
    signal taps : std_logic_vector(0 to 2 * g_taps - 1) := (others => '0');
    signal load_r, lead_r, hold_r, reference_r : std_logic := '0';
    signal samples : std_logic_vector(3 downto 0);
    signal filler  : unsigned(g_filler downto 0) := (others => '0');
    signal mixed   : std_logic := '0';
begin

    process(fast_clock)
    begin
        if rising_edge(fast_clock) then
            taps        <= serial_in & taps(0 to 2 * g_taps - 2);
            load_r      <= load;
            lead_r      <= lead;
            hold_r      <= hold;
            reference_r <= lead_r;
        end if;
    end process;
    reference <= reference_r;

    u_line_a : entity work.carry_line
    generic map(g_taps => g_taps, g_groups => g_taps / 20)
    port map(fast_clock, sample_clock, load_r, taps(0 to g_taps - 1), taps(g_taps to 2 * g_taps - 1),
             lead_r, hold_r, line_a, samples(0), samples(1));

    u_line_b : entity work.carry_line
    generic map(g_taps => g_taps, g_groups => g_taps / 20)
    port map(fast_clock, sample_clock, load_r, taps(0 to g_taps - 1), taps(g_taps to 2 * g_taps - 1),
             lead_r, hold_r, line_b, samples(2), samples(3));

    -- a linear feedback mix: nothing of it can be optimised away
    process(sample_clock)
    begin
        if rising_edge(sample_clock) then
            for i in 1 to g_filler loop
                filler(i) <= filler(i - 1) xor (filler((i * 7 + 3) mod (g_filler + 1)) and filler((i * 31 + 11) mod (g_filler + 1)));
            end loop;
            filler(0) <= samples(0) xor samples(1) xor samples(2) xor samples(3) xor filler(g_filler);
            mixed     <= filler(0);
        end if;
    end process;
    observe <= mixed;

end architecture rtl;
