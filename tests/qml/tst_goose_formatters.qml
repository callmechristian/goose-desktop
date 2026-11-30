import QtQuick
import QtTest
import "../../home/.local/lib/goose-style/GooseStyle.js" as Style

// GooseStyle's machine-number formatters (bytes, rate, percent, frequency): one wording for the
// Task Manager and every surface that shows a size, a rate, a share or a clock speed. Unknown,
// negative or junk input gives "", so a view hides the value instead of printing a dash.
TestCase {
    name: "GooseFormatters"

    readonly property var junk: [null, undefined, "", "abc", NaN, Infinity, -Infinity, -1, -0.5, true, false, {}, [], function () {}]

    function test_bytes_use_base_1024_and_the_kit_units() {
        compare(Style.bytes(0), "0 B");
        compare(Style.bytes(1), "1 B");
        compare(Style.bytes(512), "512 B");
        compare(Style.bytes(1023), "1023 B");
        compare(Style.bytes(1024), "1.0 KB");
        compare(Style.bytes(1024 * 1.4), "1.4 KB");
        compare(Style.bytes(10 * 1024), "10 KB");
        compare(Style.bytes(1024 * 1024 * 9.6), "9.6 MB");
        compare(Style.bytes(Math.pow(1024, 3) * 9.6), "9.6 GB");
        compare(Style.bytes(Math.pow(1024, 3) * 64), "64 GB");
        compare(Style.bytes(Math.pow(1024, 4) * 2), "2.0 TB");
        compare(Style.bytes(Math.pow(1024, 4) * 1500), "1500 TB", "TB is the last unit");
    }
    function test_bytes_carry_a_rounding_up_into_the_next_unit() {
        compare(Style.bytes(1023.6), "1.0 KB", "1024 B is never shown");
        compare(Style.bytes(1024 * 1023.7), "1.0 MB");
        compare(Style.bytes(Math.pow(1024, 3) * 9.97), "10 GB", "10.0 reads whole");
        compare(Style.bytes(Math.pow(1024, 3) * 9.94), "9.9 GB");
        compare(Style.bytes(1536), "1.5 KB");
        compare(Style.bytes(0.4), "0 B");
        compare(Style.bytes("2048"), "2.0 KB", "a numeric string is read");
    }
    function test_rate_adds_per_second() {
        compare(Style.rate(0), "0 B/s");
        compare(Style.rate(1024 * 1024 * 1.2), "1.2 MB/s");
        compare(Style.rate(Math.pow(1024, 3) * 12), "12 GB/s");
        compare(Style.rate(null), "");
        compare(Style.rate(-5), "");
    }
    function test_percent_is_a_share_with_a_decimal_below_ten() {
        compare(Style.percent(0), "0%");
        compare(Style.percent(0.04), "0%");
        compare(Style.percent(0.049), "0%");
        compare(Style.percent(0.05), "0.1%");
        compare(Style.percent(0.4), "0.4%");
        compare(Style.percent(9.6), "9.6%");
        compare(Style.percent(9.96), "10%", "10.0 reads whole");
        compare(Style.percent(10), "10%");
        compare(Style.percent(12), "12%");
        compare(Style.percent(12.4), "12%");
        compare(Style.percent(99.6), "100%");
        compare(Style.percent(100), "100%");
        compare(Style.percent("42"), "42%");
    }
    function test_frequency_reads_mhz_below_a_gigahertz() {
        compare(Style.frequency(0), "0 MHz");
        compare(Style.frequency(800), "800 MHz");
        compare(Style.frequency(999.4), "999 MHz");
        compare(Style.frequency(999.6), "1.0 GHz", "1000 MHz is never shown");
        compare(Style.frequency(1000), "1.0 GHz");
        compare(Style.frequency(2100), "2.1 GHz");
        compare(Style.frequency(2149), "2.1 GHz");
        compare(Style.frequency(4800), "4.8 GHz");
        compare(Style.frequency(12000), "12 GHz");
    }
    function test_nothing_and_junk_give_an_empty_string() {
        for (let i = 0; i < junk.length; ++i) {
            const value = junk[i];
            compare(Style.bytes(value), "", "bytes of " + String(value));
            compare(Style.rate(value), "", "rate of " + String(value));
            compare(Style.percent(value), "", "percent of " + String(value));
            compare(Style.frequency(value), "", "frequency of " + String(value));
        }
    }
    function test_no_formatter_ever_prints_nan_or_a_dash() {
        const samples = [0, 0.01, 1, 99.99, 1023.5, 5e5, 5e9, 5e12, 5e15];
        for (let i = 0; i < samples.length; ++i) {
            for (const text of [Style.bytes(samples[i]), Style.rate(samples[i]), Style.percent(samples[i]),
                                Style.frequency(samples[i])]) {
                verify(text.length > 0, "a value for " + samples[i]);
                verify(!/NaN|Infinity|undefined|—|-/.test(text), text);
            }
        }
    }

    function test_a_clock_time_is_24_hour_in_the_viewers_zone() {
        const at = new Date(2026, 9, 5, 14, 2, 9).getTime() / 1000;
        compare(Style.clockTime(at), "14:02");
        compare(Style.clockTime(at, {seconds: true}), "14:02:09");
        compare(Style.clockTime(new Date(2026, 9, 5, 0, 5, 0)), "00:05", "a Date works, and pads");
        compare(Style.clockTime(new Date(2026, 9, 5, 9, 7, 3).getTime() / 1000, {seconds: true}), "09:07:03");
    }
    function test_a_clock_time_for_nothing_is_empty() {
        for (const bad of [null, undefined, "", 0, "abc", NaN, Infinity, -5])
            compare(Style.clockTime(bad), "", String(bad));
    }

    function test_a_chart_ceiling_is_the_next_round_step() {
        compare(Style.niceCeiling(0), 1, "nothing to scale: a step of one");
        compare(Style.niceCeiling(-4), 1);
        compare(Style.niceCeiling(NaN), 1);
        compare(Style.niceCeiling(0.3), 0.5);
        compare(Style.niceCeiling(1), 1);
        compare(Style.niceCeiling(1.2), 2);
        compare(Style.niceCeiling(3), 5);
        compare(Style.niceCeiling(5), 5);
        compare(Style.niceCeiling(5.1), 10);
        compare(Style.niceCeiling(10), 10);
        compare(Style.niceCeiling(37), 50);
        compare(Style.niceCeiling(100), 100, "an exact power of ten stays");
        compare(Style.niceCeiling(1000), 1000);
        compare(Style.niceCeiling(1001), 2000);
        compare(Style.niceCeiling(12.4e6), 20e6);
    }
    function test_a_binary_ceiling_steps_in_a_1024_decade() {
        compare(Style.niceCeiling(300, true), 500);
        compare(Style.niceCeiling(1000, true), 1024, "1000 B tops out at 1.0 KB");
        compare(Style.niceCeiling(1536, true), 2048);
        compare(Style.niceCeiling(5000, true), 5120);
        compare(Style.niceCeiling(700 * 1024, true), 1024 * 1024);
        compare(Style.niceCeiling(6 * 1048576, true), 10 * 1048576);
        compare(Style.niceCeiling(10 * 1048576, true), 10 * 1048576);
        compare(Style.niceCeiling(0.4, true), 1);
        compare(Style.bytes(Style.niceCeiling(7.2 * 1048576, true)), "10 MB", "a label a person would write");
    }
    function test_chart_points_put_the_newest_value_on_the_right_edge() {
        const points = Style.chartPoints([0, 50, 100], 3, 100, 10, 20, 200, 100);
        compare(points.length, 3);
        compare(points[0].x, 10);
        compare(points[2].x, 210);
        compare(points[0].y, 120, "zero sits on the box's bottom");
        compare(points[1].y, 70);
        compare(points[2].y, 20, "the maximum sits on its top");
    }
    function test_chart_points_start_part_way_while_the_history_is_short() {
        const points = Style.chartPoints([10, 20], 5, 100, 0, 0, 80, 40);
        compare(points.length, 2);
        compare(points[1].x, 80);
        compare(points[0].x, 60, "one slot is w / (capacity - 1) wide");
    }
    function test_chart_points_keep_the_newest_capacity_values() {
        const points = Style.chartPoints([1, 2, 3, 4, 5, 6], 3, 10, 0, 0, 100, 10);
        compare(points.length, 3);
        compare(points[0].y, 10 - 4 / 10 * 10, "the oldest shown is the fourth value");
        compare(points[2].y, 10 - 6 / 10 * 10);
    }
    function test_chart_points_clamp_and_ignore_junk() {
        const points = Style.chartPoints([500, -3, "x", NaN, null], 5, 100, 0, 0, 40, 10);
        compare(points.length, 5);
        compare(points[0].y, 0, "above the maximum clamps to the top");
        for (let i = 1; i < 5; ++i)
            compare(points[i].y, 10, "junk and negatives read as zero");
        compare(Style.chartPoints(null, 60, 100, 0, 0, 10, 10).length, 0);
        compare(Style.chartPoints([5], 60, 0, 0, 0, 10, 10)[0].y, 0, "no maximum scales by one, so 5 clamps to the top");
        compare(Style.chartPoints([0.5], 60, 0, 0, 0, 10, 10)[0].y, 5);
    }
}
