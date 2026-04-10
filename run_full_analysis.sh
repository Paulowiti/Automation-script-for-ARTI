#!/bin/bash

# =================================================================
#  MASTER SIMULATION CONFIGURATION
# =================================================================
# Lyon 237 metres
#PROJECT="lyon"            # (-p) Name
#ALTITUDE="23700"          # (-k) Altitude in cm
#MAG_H="22.6"            # (-o) Bx
#MAG_Z="41.9"            # (-q) Bz
# Chyulu 1500 metres
#PROJECT="E2_41_EQ1"            # (-p) Name
#ALTITUDE="150000"          # (-k) Altitude in cm
#MAG_H="30.1"            # (-o) Bx
#MAG_Z="-14.4"            # (-q) Bz
# paris
PROJECT="paris_45m_14"
ALTITUDE="4500"
MAG_H="20.9"
MAG_Z="43.7"
#
RUN_NUM="78010"           # (-v) Run Number
TIME="3600"                  # (-t) Time in seconds
MODEL="QGSIII"            # (-h) Model
ATM_MODEL="E2"               # (-c) Atm_model
USER="username"           # (-u) Username
MAX_CORES=10              # CPU Limit (Updated from 4 to 10 for i5-13420H)

# Paths
SIMS_DIR="/opt/arti/sims"
RUN_DIR="/opt/corsika/run"
ANALYSIS_TOOL_PATH="../../../arti/analysis" 

# Calculate Padded Time (e.g., 1 -> 000001)
PADDED_TIME=$(printf "%06d" $TIME)

# =================================================================
# 1. RUNNING SIMULATION SETUP
# =================================================================
echo "-----------------------------------------------------"
echo "STARTING SIMULATION: $PROJECT ($TIME seconds)"
echo "-----------------------------------------------------"

cd "$SIMS_DIR" || { echo "Error: Could not find $SIMS_DIR"; exit 1; }

./do_sims.sh -w "$RUN_DIR" \
    -p "$PROJECT" \
    -v "$RUN_NUM" \
    -h "$MODEL" \
    -f fluka \
    -u "$USER" \
    -t "$TIME" \
    -k "$ALTITUDE" \
    -o "$MAG_H" \
    -q "$MAG_Z" \
    -c "$ATM_MODEL"

# =================================================================
# 2. EXECUTING RUN SCRIPTS (CRASH PROTECTION)
# =================================================================
echo "Moving to run directory: $RUN_DIR"
cd "$RUN_DIR" || exit 1

FOUND_SCRIPTS=0

echo "Looking for scripts matching: go-${PROJECT}_${PADDED_TIME}-*.sh"

for script in go-${PROJECT}_${PADDED_TIME}-*.sh; do
    if [ -f "$script" ]; then

        # --- CPU LOAD BALANCER ---
        # Waits if 10 or more corsika jobs are running
        while [ $(pgrep -c -f "corsika") -ge $MAX_CORES ]; do
            echo " [WAITING] CPU full... ($(pgrep -c -f "corsika") jobs running)"
            sleep 10
        done

        echo " [LAUNCH] Running: $script"
        chmod +x "$script"
        ./"$script"
        FOUND_SCRIPTS=$((FOUND_SCRIPTS+1))

        sleep 2 # Short pause to let process start
    fi
done

if [ "$FOUND_SCRIPTS" -eq 0 ]; then
    echo "ERROR: No scripts found! Check your Project Name and Time."
    exit 1
fi

echo "All scripts launched. Waiting for completion..."

# --- FINAL WAIT ---
# Essential: Wait for ALL simulations to finish before analyzing
while [ $(pgrep -c -f "corsika") -gt 0 ]; do
    REMAINING=$(pgrep -c -f "corsika")
    echo " [FINISHING] Waiting for $REMAINING simulation(s)..."
    sleep 10
done

# =================================================================
# 3. POST-PROCESSING (ADAPTIVE MODE)
# =================================================================
TARGET_FOLDER="${PROJECT}_${PADDED_TIME}"
cd "$TARGET_FOLDER" || { echo "ERROR: Output folder $TARGET_FOLDER not found!"; exit 1; }

echo "Entering data folder: $TARGET_FOLDER"

# --- Step A: Check Logs (Handles .lst AND .lst.bz2) ---
echo "--- Step A: Checking Logs ---"
for file in DAT*.lst*; do
    if [ -f "$file" ]; then
        echo -n "$file: "
        # Use bzcat if compressed, cat if not
        if [[ "$file" == *.bz2 ]]; then
            bzcat "$file" | tail -n 1
        else
            tail -n 1 "$file"
        fi
    fi
done

# --- Step B: Main Analysis (Handles .bz2 AND Uncompressed) ---
echo "--- Step B: Main Analysis Loop ---"
COUNT=0
# Loop over files starting with DAT followed by numbers (ignoring .input/.lst)
for i in DAT[0-9]*; do
    # Skip if it has an extension like .input or .lst
    if [[ "$i" == *.* ]] && [[ "$i" != *.bz2 ]]; then continue; fi

    if [ -f "$i" ]; then
        # Determine Run ID
        # Remove .bz2 if present
        j=$(echo $i | sed -e 's/.bz2//')
        # Remove DAT to get ID
        u=$(echo $j | sed -e 's/DAT//')

        echo "Processing Run ID: $u (File: $i)"

        # Run Analysis
        # If compressed, unzip first. If not, just pipe name.
        if [[ "$i" == *.bz2 ]]; then
            bzip2 -d -k $i
            echo $j | ${ANALYSIS_TOOL_PATH}/lagocrkread | ${ANALYSIS_TOOL_PATH}/analysis -p -v $u
            rm $j
        else
            # Uncompressed case (Your current situation)
            echo $j | ${ANALYSIS_TOOL_PATH}/lagocrkread | ${ANALYSIS_TOOL_PATH}/analysis -p -v $u
        fi
        COUNT=$((COUNT+1))
    fi
done

if [ "$COUNT" -eq 0 ]; then
    echo "ERROR: No DAT files found to analyze!"
    exit 1
fi

# --- Step C: Shower Analysis (Handles .sec.bz2 AND .sec) ---
echo "--- Step C: Shower Analysis ---"
# Check for any secondary files
if ls *sec* 1> /dev/null 2>&1; then
    # We construct the cat command based on file type
    if ls *sec.bz2 1> /dev/null 2>&1; then
        CAT_CMD="bzcat *sec.bz2"
    else
        CAT_CMD="cat *sec"
    fi

    # Run Showers
    eval $CAT_CMD | ${ANALYSIS_TOOL_PATH}/showers -a 10 -d 10 -c 956. -n 1 1 -v salida
else
    echo "Warning: No *sec files found. Analysis step B might have failed."
fi

# --- Step D: Final Output ---
echo "--- Step D: Final Check ---"
if [ -f "salida.shw.bz2" ]; then
    bunzip2 -f salida.shw.bz2
fi

if [ -f "salida.shw" ]; then
    echo "====================================================="
    echo "SUCCESS! Output file created:"
    echo "$RUN_DIR/$TARGET_FOLDER/salida.shw"
    echo "====================================================="
else
    echo "ERROR: salida.shw was NOT created. Check logs above."
fi
