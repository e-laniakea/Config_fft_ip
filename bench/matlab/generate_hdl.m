% Called from repository root. Generated HDL stays under build/hdlcoder.
root = fileparts(fileparts(fileparts(mfilename('fullpath'))));
out  = fullfile(root, 'build', 'hdlcoder');
if ~exist(out, 'dir'), mkdir(out); end
cd(out);
mdl = 'fftbench';
if bdIsLoaded(mdl), close_system(mdl, 0); end
new_system(mdl);
load_system('dsphdlxfrm2');
set_param(mdl, 'Solver', 'FixedStepDiscrete', 'FixedStep', '1');
s = [mdl '/hdlfft'];
add_block('built-in/Subsystem', s);
for parent = {mdl, s}
    a = parent{1};
    add_block('built-in/Inport',  [a '/din'],  'Port', '1', 'OutDataTypeStr', 'fixdt(1,14,0)', 'SignalType', 'complex', 'SampleTime', '1');
    add_block('built-in/Inport',  [a '/vin'],  'Port', '2', 'OutDataTypeStr', 'boolean', 'SampleTime', '1');
    add_block('built-in/Outport', [a '/dout'], 'Port', '1');
    add_block('built-in/Outport', [a '/vout'], 'Port', '2');
end
add_block('dsphdlxfrm2/FFT', [s '/fftcore'], 'FFTLength', '128', 'BitReversedOutput', 'off', 'Normalize', 'off', 'RoundingMethod', 'Convergent');
for pair = {{mdl, 'hdlfft'}, {s, 'fftcore'}}
    a = pair{1}{1}; c = pair{1}{2};
    add_line(a, 'din/1', [c '/1']);
    add_line(a, 'vin/1', [c '/2']);
    add_line(a, [c '/1'], 'dout/1');
    add_line(a, [c '/2'], 'vout/1');
end
save_system(mdl);
makehdl(s, 'TargetLanguage', 'Verilog', 'TargetDirectory', out);
