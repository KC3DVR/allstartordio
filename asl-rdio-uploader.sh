#!/bin/bash
#
# AllStarLink to Rdio-Scanner Audio Upload Plugin
# This script captures audio from AllStarLink nodes and uploads to rdio-scanner
#
# Installation:
# 1. Save this script to /usr/local/bin/asl-rdio-uploader.sh
# 2. Make it executable: chmod +x /usr/local/bin/asl-rdio-uploader.sh
# 3. Edit the configuration section below
# 4. Add audio hooks to your rpt.conf (see instructions below)
#

# ============================================================================
# CONFIGURATION - Edit these values for your setup
# ============================================================================

# Rdio-Scanner API Configuration
RDIO_URL="http://192.168.1.100:3000/api/call-upload"
RDIO_API_KEY="your-api-key-here"

# System Configuration (matches your rdio-scanner system setup)
SYSTEM_ID="1"
SYSTEM_LABEL="AllStarLink"

# Node Configuration
NODE_NUMBER="1999"  # Your AllStarLink node number
TALKGROUP_ID="1"
TALKGROUP_LABEL="Repeater"
TALKGROUP_GROUP="Amateur Radio"
TALKGROUP_TAG="AllStarLink Node"

# Audio Recording Settings
AUDIO_DIR="/tmp/asl-rdio-recordings"
MIN_AUDIO_LENGTH=1  # Minimum seconds of audio to upload
SAMPLE_RATE=8000    # AllStarLink uses 8kHz
AUDIO_FORMAT="wav"  # Output format for rdio-scanner

# Frequency (in Hz) - optional, set to 0 if not applicable
FREQUENCY=146520000  # Example: 146.520 MHz = 146520000 Hz

# Debug mode (set to 1 for verbose logging)
DEBUG=0

# ============================================================================
# DO NOT EDIT BELOW THIS LINE UNLESS YOU KNOW WHAT YOU'RE DOING
# ============================================================================

# Create audio directory if it doesn't exist
mkdir -p "$AUDIO_DIR"

# Logging function
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$AUDIO_DIR/asl-rdio-uploader.log"
    if [ "$DEBUG" -eq 1 ]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1"
    fi
}

# Function to record audio from Asterisk/app_rpt
record_audio() {
    local node=$1
    local output_file=$2
    local duration=${3:-30}  # Default 30 seconds max
    
    log "Starting audio recording for node $node"
    
    # Use MixMonitor to record the audio
    # This command should be called from Asterisk dialplan
    asterisk -rx "rpt mixmonitor $node $output_file wav"
    
    return $?
}

# Function to stop recording
stop_recording() {
    local node=$1
    
    log "Stopping audio recording for node $node"
    asterisk -rx "rpt stopmixmonitor $node"
}

# Function to upload audio to rdio-scanner
upload_to_rdio() {
    local audio_file=$1
    
    if [ ! -f "$audio_file" ]; then
        log "ERROR: Audio file not found: $audio_file"
        return 1
    fi
    
    # Check file size (must be > 0)
    local file_size=$(stat -f%z "$audio_file" 2>/dev/null || stat -c%s "$audio_file" 2>/dev/null)
    if [ "$file_size" -eq 0 ]; then
        log "ERROR: Audio file is empty: $audio_file"
        rm -f "$audio_file"
        return 1
    fi
    
    # Check audio duration
    local duration=$(soxi -D "$audio_file" 2>/dev/null)
    if [ -z "$duration" ] || [ "${duration%.*}" -lt "$MIN_AUDIO_LENGTH" ]; then
        log "Audio too short (${duration}s), skipping upload"
        rm -f "$audio_file"
        return 1
    fi
    
    log "Uploading audio file: $audio_file (${duration}s)"
    
    # Prepare timestamp in RFC3339 format
    local timestamp=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")
    
    # Prepare filename
    local filename=$(basename "$audio_file")
    
    # Upload to rdio-scanner using curl
    local response=$(curl -s -w "\n%{http_code}" \
        -F "audio=@${audio_file}" \
        -F "audioName=${filename}" \
        -F "audioType=audio/x-wav" \
        -F "dateTime=${timestamp}" \
        -F "frequency=${FREQUENCY}" \
        -F "frequencies=[]" \
        -F "key=${RDIO_API_KEY}" \
        -F "patches=[]" \
        -F "source=${NODE_NUMBER}" \
        -F "sources=[]" \
        -F "system=${SYSTEM_ID}" \
        -F "systemLabel=${SYSTEM_LABEL}" \
        -F "talkgroup=${TALKGROUP_ID}" \
        -F "talkgroupGroup=${TALKGROUP_GROUP}" \
        -F "talkgroupLabel=${TALKGROUP_LABEL}" \
        -F "talkgroupTag=${TALKGROUP_TAG}" \
        "${RDIO_URL}" 2>&1)
    
    local http_code=$(echo "$response" | tail -n1)
    local body=$(echo "$response" | head -n-1)
    
    if [ "$http_code" -eq 200 ] || [ "$http_code" -eq 201 ]; then
        log "SUCCESS: Audio uploaded successfully (HTTP $http_code)"
        rm -f "$audio_file"
        return 0
    else
        log "ERROR: Upload failed (HTTP $http_code): $body"
        return 1
    fi
}

# Function to start monitoring a node
start_monitoring() {
    local node=$1
    
    log "Starting audio monitoring for node $node"
    
    # Create a unique filename based on timestamp
    local timestamp=$(date +%s)
    local audio_file="${AUDIO_DIR}/node_${node}_${timestamp}.${AUDIO_FORMAT}"
    
    # Start recording
    record_audio "$node" "$audio_file"
    
    # Store the filename for later use
    echo "$audio_file" > "${AUDIO_DIR}/.current_recording_${node}"
}

# Function to stop monitoring and upload
stop_monitoring_and_upload() {
    local node=$1
    
    log "Stopping monitoring and uploading for node $node"
    
    # Stop recording
    stop_recording "$node"
    
    # Get the current recording filename
    local recording_file="${AUDIO_DIR}/.current_recording_${node}"
    if [ -f "$recording_file" ]; then
        local audio_file=$(cat "$recording_file")
        rm -f "$recording_file"
        
        # Wait a moment for file to finalize
        sleep 1
        
        # Upload to rdio-scanner
        upload_to_rdio "$audio_file"
    else
        log "WARNING: No active recording found for node $node"
    fi
}

# Main command handler
case "${1:-}" in
    start)
        start_monitoring "${2:-$NODE_NUMBER}"
        ;;
    stop)
        stop_monitoring_and_upload "${2:-$NODE_NUMBER}"
        ;;
    upload)
        if [ -z "$2" ]; then
            log "ERROR: No audio file specified for upload"
            exit 1
        fi
        upload_to_rdio "$2"
        ;;
    test)
        log "Testing configuration..."
        echo "Rdio-Scanner URL: $RDIO_URL"
        echo "System ID: $SYSTEM_ID"
        echo "Node Number: $NODE_NUMBER"
        echo "Audio Directory: $AUDIO_DIR"
        
        # Test API connectivity
        response=$(curl -s -o /dev/null -w "%{http_code}" "${RDIO_URL%/api/call-upload}")
        if [ "$response" -eq 200 ] || [ "$response" -eq 404 ]; then
            echo "✓ Rdio-Scanner server is reachable"
        else
            echo "✗ Cannot reach Rdio-Scanner server (HTTP $response)"
        fi
        ;;
    *)
        echo "AllStarLink to Rdio-Scanner Audio Upload Plugin"
        echo ""
        echo "Usage: $0 {start|stop|upload|test} [node_number|audio_file]"
        echo ""
        echo "Commands:"
        echo "  start [node]    - Start recording audio from node"
        echo "  stop [node]     - Stop recording and upload to rdio-scanner"
        echo "  upload <file>   - Upload a specific audio file"
        echo "  test            - Test configuration and connectivity"
        echo ""
        echo "Configuration file: $0"
        echo "Edit the CONFIGURATION section at the top of this script"
        exit 1
        ;;
esac

exit 0
