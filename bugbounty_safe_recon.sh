#!/bin/bash

# ==========================================
# BountyGuard Recon V3 - The Master Pipeline
# ==========================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

echo -e "${GREEN}[*] Starting BountyGuard Recon V3...${NC}"
echo -n "Enter the target domain (e.g., example.com): "
read DOMAIN

echo -e "\nSelect Reconnaissance Mode:"
echo "1) Passive (Stealth - crt.sh, subfinder, assetfinder, amass)"
echo "2) Active (Probing - Full pipeline + httpx table + gowitness screenshots)"
echo -n "Mode (1 or 2): "
read MODE

# ==========================================
# PASSIVE ASSET AGGREGATION PIPELINE
# ==========================================
run_passive_pipeline() {
    echo -e "\n${YELLOW}[*] Phase 1: Mega-Subdomain Aggregation...${NC}"
    
    echo -e "${BLUE}[+] Running crt.sh (Certificate Transparency)...${NC}"
    # Added a 15-second timeout because crt.sh often crashes or hangs
    curl -m 15 -s "https://crt.sh/?q=%25.$DOMAIN&output=json" | jq -r '.[].name_value' 2>/dev/null | sed 's/\*\.//g' > crt_subs.txt
    
    echo -e "${BLUE}[+] Running Assetfinder...${NC}"
    assetfinder --subs-only "$DOMAIN" > assetfinder_subs.txt
    
    echo -e "${BLUE}[+] Running Subfinder...${NC}"
    subfinder -d "$DOMAIN" -all -silent > subfinder_subs.txt
    
    echo -e "${BLUE}[+] Running Amass (Passive Mode - This may take a few minutes)...${NC}"
    amass enum -passive -d "$DOMAIN" > amass_subs.txt 2>/dev/null

    # Combine all files and remove duplicates
    echo -e "${YELLOW}[*] Merging results and removing duplicates...${NC}"
    cat crt_subs.txt assetfinder_subs.txt subfinder_subs.txt amass_subs.txt 2>/dev/null | sort -u > all_passive_subs.txt
    
    # Cleanup individual files
    rm crt_subs.txt assetfinder_subs.txt subfinder_subs.txt amass_subs.txt

    echo -e "${GREEN}[+] Passive Phase Complete! Found $(wc -l < all_passive_subs.txt) unique subdomains.${NC}"
}

if [ "$MODE" == "1" ]; then
    run_passive_pipeline
    echo "[*] Results saved to all_passive_subs.txt"
    exit 0

# ==========================================
# ACTIVE MODE
# ==========================================
elif [ "$MODE" == "2" ]; then
    echo -e "\n${RED}[!] Starting ACTIVE Recon...${NC}"
    
    # 1. Collect Custom Rules
    echo -n "Enter Custom Header (e.g., X-Bug-Bounty: hacker123) or leave blank: "
    read CUSTOM_HEADER
    
    echo -n "Enter Rate Limit (requests per second) [Default: 10]: "
    read RATE_LIMIT
    RATE_LIMIT=${RATE_LIMIT:-10}

    echo -n "Enter custom User-Agent or leave blank for default: "
    read USER_AGENT

    # 2. The Safety Check
    if [ -z "$CUSTOM_HEADER" ] && [ -z "$USER_AGENT" ]; then
        echo -e "\n${RED}[WARNING] You are running an ACTIVE scan with NO custom headers or User-Agent!${NC}"
        echo -n "Are you absolutely sure you want to proceed? (y/n): "
        read CONFIRM
        
        if [[ "$CONFIRM" != "y" && "$CONFIRM" != "Y" ]]; then
            echo -e "${YELLOW}[*] Scan aborted by user. Stay safe!${NC}"
            exit 1
        fi
    fi

    # 3. Build Dynamic Commands
    HTTPX_CMD="httpx -rl $RATE_LIMIT -tech-detect -json -title -status-code -silent"
    GOWITNESS_CMD="gowitness scan file -f alive_urls_only.txt --threads 5"
    
    if [ ! -z "$CUSTOM_HEADER" ]; then
        HTTPX_CMD="$HTTPX_CMD -H \"$CUSTOM_HEADER\""
        GOWITNESS_CMD="$GOWITNESS_CMD --header \"$CUSTOM_HEADER\""
    fi
    
    if [ ! -z "$USER_AGENT" ]; then
        HTTPX_CMD="$HTTPX_CMD -H \"User-Agent: $USER_AGENT\""
        GOWITNESS_CMD="$GOWITNESS_CMD --header \"User-Agent: $USER_AGENT\""
    fi

    # 4. Execute the Passive Pipeline first to get the targets
    run_passive_pipeline

    # 5. Execute HTTPX
    echo -e "\n${YELLOW}[*] Phase 2: Active Web Probing & Tech Enumeration (httpx)...${NC}"
    cat all_passive_subs.txt | eval $HTTPX_CMD > active_alive_targets.json
    
    # ---------------------------------------------------------
    # TERMINAL ASCII TABLE GENERATION (SORTED)
    # ---------------------------------------------------------
    echo -e "\n${BLUE}[*] Formatting results into a sorted ASCII grid...${NC}"
    echo -e "TARGET URL\tSTATUS\tPAGE TITLE\tTECHNOLOGIES" > temp_data.tsv
    
    # We use jq -s to 'slurp' the JSON, sort it by status code, and then format it!
    cat active_alive_targets.json | jq -r -s '
      sort_by(.status_code) | .[] | 
      [
        .url, 
        (.status_code | tostring), 
        (.title // "N/A" | .[0:40]), 
        (.tech // [] | join(", ") | if length == 0 then "None" else . end)
      ] | @tsv
    ' >> temp_data.tsv

    awk -F'\t' '
    BEGIN {
        w1=35; w2=6; w3=40; w4=375
        border = sprintf("+-%-*s-+-%-*s-+-%-*s-+-%-*s-+", w1,"", w2,"", w3,"", w4,"")
        gsub(/ /, "-", border)
    }
    {
        if (NR == 1) {
            print border
            printf "| %-*s | %-*s | %-*s | %-*s |\n", w1, $1, w2, $2, w3, $3, w4, $4
            print border
        } else {
            printf "| %-*s | %-*s | %-*s | %-*s |\n", w1, substr($1,1,w1), w2, $2, w3, substr($3,1,w3), w4, substr($4,1,w4)
        }
    }
    END { print border }' temp_data.tsv > final_ascii_table.txt

    echo -e "\n${GREEN}[+] Live Targets Overview:${NC}"
    cat final_ascii_table.txt | \
    sed "s/| 200    |/| ${GREEN}200${NC}    |/g" | \
    sed "s/| 301    |/| ${YELLOW}301${NC}    |/g" | \
    sed "s/| 302    |/| ${YELLOW}302${NC}    |/g" | \
    sed "s/| 401    |/| ${RED}401${NC}    |/g" | \
    sed "s/| 403    |/| ${RED}403${NC}    |/g" | \
    sed "s/| 404    |/| ${RED}404${NC}    |/g" | \
    sed "s/| 5[0-9][0-9]  |/| ${RED}&${NC}  |/g"
    
    # ---------------------------------------------------------
    # GOWITNESS VISUAL RECON
    # ---------------------------------------------------------
    echo -e "\n${YELLOW}[*] Phase 3: Capturing Visual Screenshots (gowitness)...${NC}"
    # Extract just the plain URLs for gowitness to use
    cat active_alive_targets.json | jq -r '.url' > alive_urls_only.txt
    
    eval $GOWITNESS_CMD
    
    # Cleanup temporary files
    rm temp_data.tsv alive_urls_only.txt
    
    echo -e "\n${GREEN}[+] Active Recon Complete!${NC}"
    echo "[*] Master Subdomain List: all_passive_subs.txt"
    echo "[*] Raw JSON Data: active_alive_targets.json"
    echo "[*] ASCII Table: final_ascii_table.txt"
    echo "[*] Run 'gowitness report server' to view all captured screenshots in your browser."

else
    echo -e "${RED}[!] Invalid option selected. Exiting.${NC}"
    exit 1
fi