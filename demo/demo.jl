# What the demo's scripts share: its papers, and a working config made from config.toml.

using TOML

const DEMO = @__DIR__
"Where the demo's scripts keep what they make, outside the checkout."
const DEMO_CACHE = joinpath(get(ENV, "XDG_CACHE_HOME", joinpath(homedir(), ".cache")), "zemi", "demo")
"""
The demo dataset (see make_dataset.jl), which the other scripts import. Not under the cache: making
it again reads and summarizes every paper.
"""
const DEMO_DATASET = joinpath(get(ENV, "XDG_DATA_HOME", joinpath(homedir(), ".local", "share")), "zemi", "demo", "dataset")

# The papers the demo group has read: each CC BY or CC0 on arXiv, since the demo publishes their
# text and figures.
const PAPERS = [
    "2103.11035",   # CC0    Modeling coral reef bleaching recovery through KCC-theory
    "2511.12234",   # CC BY  Statistical and machine learning approaches for coral bleaching assessment
    "2604.13131",   # CC BY  Depth-resolved coral reef thermal fields from satellite SST and loggers
    "2605.23487",   # CC BY  Rate-induced tipping in a coral reef ecosystem
    "2606.14955",   # CC BY  Dynamics of coral-macroalgae interactions under crowding
    "2209.08974",   # CC BY  Zigzag persistence for coral reef resilience
    "2203.05645",   # CC BY  Millimeter-scale topography enables coral larval settlement
    "2401.17216",   # CC BY  Surface topography and benthic boundary layer flow
    "2405.07491",   # CC BY  Bifurcations and chaos control in a discrete-time coral reef model
    "2310.04887",   # CC BY  Symmetry-based model selection for coral population growth
    "2406.19591",   # CC BY  Uncertainty quantification for biphasic coral growth
    "2111.04003",   # CC BY  Predicting gross community production of coral reefs
    "2603.03237",   # CC BY  Topology of multi-species localization
    "2502.13495",   # CC BY  Monthly marine heatwave forecasts in New Zealand
    "2412.04475",   # CC BY  Marine heatwave forecasts with deep learning
    "2505.22071",   # CC BY  Ocean-E2E: forecasting extreme marine heatwaves
    "2601.01864",   # CC BY  Extending SST anomaly forecasts
    "2608.10022",   # CC BY  Statistical downscaling of sea surface temperature
    "1903.10322",   # CC BY  Biophysical connectivity in coastal reserve design
    "2202.03096",   # CC0    Inter-specific seagrass interactions
    "2304.09693",   # CC BY  Seagrass species competition
    "2204.11559",   # CC0    Global warming and Western Mediterranean seagrasses
]
# The paper of the day the dataset carries, with its analysis.
const DAILY = "2203.05645"

# The papers the group has recorded but not read: known by their arXiv records and abstracts (arXiv's
# metadata, abstracts included, is CC0), with the reference lists fetched for them. They fill out the
# library the landscape and the explore page lay out. Found by find_papers.jl, each with its search.
const RECORDED = [
    "2410.20436",    # reefs         CoralSCOP-LAT: Labeling and Analyzing Tool for Coral Reef Images with Dense Mask
    "2501.16891",    # reefs         Hydrodynamics of In-Canopy Flow in Synthetically Generated Coral Reefs Under Oscillatory W
    "2501.15237",    # reefs         A Comparative Hydrodynamic Characterization of the Flow Through Regular and Stochastically
    "2305.02330",    # reefs         Robot Goes Fishing: Rapid, High-Resolution Biological Hotspot Mapping in Coral Reefs with 
    "2507.10449",    # reefs         CoralVQA: A Large-Scale Visual Question Answering Dataset for Coral Reef Image Understandi
    "2309.12804",    # reefs         Scalable Semantic 3D Mapping of Coral Reefs with Deep Learning
    "2503.23012",    # reefs         Multi-label classification for multi-temporal, multi-spatial coral reef condition monitori
    "2105.02140",    # reefs         A Bayesian latent allocation model for clustering compositional data with application to t
    "2503.20000",    # reefs         The Coralscapes Dataset: Semantic Scene Understanding in Coral Reefs
    "0809.5225",     # reefs         Modeling Fish Biomass Structure at Near Pristine Coral Reefs and Degradation by Fishing
    "2207.02475",    # reefs         Integrative omics framework for characterization of coral reef ecosystems from the Tara Pa
    "2609.12826",    # reefs         CoralscapesV2: Panoptic and Fine-Grained Visual Scene Understanding in Coral Reefs
    "2212.04132",    # reefs         Combining Photogrammetric Computer Vision and Semantic Segmentation for Fine-grained Under
    "2412.08228",    # reefs         Hierarchical Classification for Automated Image Annotation of Coral Reef Benthic Structure
    "2501.10231",    # reefs         Excitable dynamics and coral reef formation: A simple model of macro-scale structure devel
    "2511.00021",    # reefs         Deep Learning Models for Coral Bleaching Classification in Multi-Condition Underwater Imag
    "2502.17883",    # reefs         From underwater to aerial: a novel multi-scale knowledge distillation approach for coral r
    "2502.20154",    # reefs         Cutting-edge 3D reconstruction solutions for underwater coral reef images: A review and co
    "0811.3657",     # reefs         General Mechanisms for Inverted Biomass Pyramids in Ecosystems
    "2506.11335",    # reefs         Measuring and Minimizing Disturbance of Marine Animals to Underwater Vehicles
    "1904.02049",    # reefs         No evidence of fish biodiversity effects on coral reef ecosystem functioning across scales
    "2505.22250",    # reefs         YH-MINER: Multimodal Intelligent System for Natural Ecological Reef Metric Extraction
    "2411.19361",    # reefs         Population dynamics in the global coral symbiont network under temperature variations
    "2511.05349",    # reefs         Passive Acoustic-based Composite Indices for Reef Health Monitoring in Noisy Tropical wate
    "2006.00741",    # reefs         Correcting misclassification errors in crowdsourced ecological data: A Bayesian perspectiv
    "2510.16730",    # reefs         UKANFormer: Noise-Robust Semantic Segmentation for Coral Reef Mapping via a Kolmogorov-Arn
    "2405.06033",    # reefs         ReefGlider: A highly maneuverable vectored buoyancy engine based underwater robot
    "2009.07775",    # reefs         Stokes drift through corals
    "2407.18289",    # reefs         MARINE: A Computer Vision Model for Detecting Rare Predator-Prey Interactions in Animal Vi
    "2509.21957",    # reefs         Toward a digital twin of the Great Barrier Reef: impact of extreme model resolution on tid
    "2008.09521",    # reefs         Evaluation of the cumulated impacts on the marine resource of a socio-ecological coral sys
    "1510.04811",    # reefs         Quantification in-the-wild: data-sets and baselines
    "2309.00694",    # reefs         Inferring Long-term Dynamics of Ecological Communities Using Combinatorics
    "2211.07648",    # reefs         Removing fluid lensing effects from spatial images
    "2511.00022",    # reefs         Automating Coral Reef Fish Family Identification on Video Transects Using a YOLOv8-Based D
    "2306.03307",    # reefs         Reef Elegy: An Auditory Display of Hawaii's 2019 Coral Bleaching Data
    "1809.03594",    # reefs         Underwater Surveying via Bearing only Cooperative Localization
    "1904.06437",    # reefs         Real-time Model-based Image Color Correction for Underwater Robots
    "2507.16941",    # reefs         Multi-agent Reinforcement Learning for Robotized Coral Reef Sample Collection
    "2201.13111",    # reefs         Statistical Downscaling of Model Projections with Multivariate Basis Graphical Lasso
    "1509.07979",    # reefs         Anomaly Detection in Unstructured Environments using Bayesian Nonparametric Scene Modeling
    "2308.04218",    # reefs         AquaSAM: Underwater Image Foreground Segmentation
    "2507.10563",    # reefs         A Biomimetic Way for Coral-Reef-Inspired Swarm Intelligence for Carbon-Neutral Wastewater 
    "1903.03214",    # reefs         Streaming Scene Maps for Co-Robotic Exploration in Bandwidth Limited Environments
    "2304.01988",    # reefs         SM/VIO: Robust Underwater State Estimation Switching Between Model-based and Visual Inerti
    "2308.14373",    # reefs         How thermal priming of coral gametes shapes fertilization success
    "2307.16357",    # reefs         Communicating uncertainty in Indigenous sea Country monitoring with Bayesian statistics: t
    "2404.16436",    # reefs         Leveraging tropical reef, bird and unrelated sounds for superior transfer learning in mari
    "2311.13661",    # reefs         BenthIQ: a Transformer-Based Benthic Classification Model for Coral Restoration
    "2012.09982",    # reefs         Deep embedded clustering of coral reef bioacoustics
    "2205.04612",    # reefs         Reconfigurable Robots for Scaling Reef Restoration
    "2001.00330",    # reefs         Close-Proximity Underwater Terrain Mapping Using Learning-based Coarse Range Estimation
    "1506.03344",    # reefs         Predicting catastrophic shifts
    "1906.07208",    # reefs         Heterogeneous Robot Teams for Informative Sampling
    "2409.16902",    # reefs         Underwater Camouflaged Object Tracking Meets Vision-Language SAM2
    "1210.1204",     # reefs         Early Warning Signals and the Prosecutor's Fallacy
    "2207.02784",    # reefs         Relative Sea Level and Abrupt Mass Unloading
    "2501.06273",    # reefs         Underwater Image Enhancement using Generative Adversarial Networks: A Survey
    "2301.10876",    # reefs         Reef-insight: A framework for reef habitat mapping with clustering methods via remote sens
    "2509.17299",    # reefs         Automated Coral Spawn Monitoring for Reef Restoration: The Coral Spawn and Larvae Imaging 
    "2202.13487",    # reefs         Point Label Aware Superpixels for Multi-species Segmentation of Underwater Imagery
    "2308.04337",    # bleaching     Pengembangan Model untuk Mendeteksi Kerusakan pada Terumbu Karang dengan Klasifikasi Citra
    "1808.05298",    # bleaching     Monitoring through many eyes: Integrating disparate datasets to improve monitoring of the 
    "1708.06114",    # bleaching     Modelling the coupling between ocean and atmosphere; the global signature of the El Niño/L
    "2002.04362",    # bleaching     Conditional Modelling of Spatio-Temporal Extremes for Red Sea Surface Temperatures
    "2505.17483",    # bleaching     Hyperspectral in situ remote sensing of water surface nitrate in the Fitzroy River estuary
    "1712.05597",    # seagrass      Experimental assessment of critical anthropogenic sediment burial in eelgrass Zostera mari
    "2412.16147",    # seagrass      SeagrassFinder: Deep Learning for Eelgrass Detection and Coverage Estimation in the Wild
    "2504.10750",    # seagrass      Real-time Seafloor Segmentation and Mapping
    "1902.10240",    # seagrass      New insights into the population genetics of partially clonal organisms: when seagrass dat
    "q-bio/0611006", # seagrass      Benthic inputs as predictors of seagrass (Posidonia oceanica) fish farm-induced decline
    "2402.14459",    # seagrass      Machine Learning Reveals Large-scale Impact of Posidonia Oceanica on Mediterranean Sea Wat
    "0810.3488",     # seagrass      Network analysis identifies weak and strong links in a metapopulation system
    "2511.13799",    # seagrass      Symbiotic causal network of seagrass-bacteria-algae-diatoms interactions
    "1902.11114",    # seagrass      Imaging and Classification Techniques for Seagrass Mapping and Monitoring: A Comprehensive
    "2202.06182",    # seagrass      Estimation of symbiotic bacterial structure in a sustainable seagrass ecosystem on recycle
    "2303.00973",    # seagrass      Image Labels Are All You Need for Coarse Seagrass Segmentation
    "0804.2499",     # seagrass      Modeling approach to regime shifts of primary production in shallow coastal ecosystems
    "2202.12996",    # seagrass      Seagrass deformation affects fluid instability and tracer exchange in canopy flow
    "2103.05226",    # seagrass      DeepSeagrass Dataset
    "2201.12200",    # seagrass      Blue Ceramics: Co-designing Morphing Ceramics for Seagrass Meadow Restoration
    "1709.01072",    # seagrass      Fairy circle landscapes under the sea
    "2606.07949",    # seagrass      Feasibility to detect rapid change and disappearance of seagrass: Lessons from nearly 80 y
    "1909.02747",    # seagrass      Eelgrass beds and oyster farming at a lagoon before and after the Great East Japan Earthqu
    "2206.05390",    # seagrass      Overcoming Annotation Bottlenecks in Underwater Fish Segmentation: A Robust Self-Supervise
    "2201.06926",    # seagrass      Spatiotemporal Modeling of Nursery Habitat Using Bayesian Inference: Environmental Drivers
    "1807.03117",    # seagrass      Deep Semantic Segmentation in an AUV for Online Posidonia Oceanica Meadows identification
    "q-bio/0703067", # seagrass      Evolutionary and Ecological Trees and Networks
    "2608.24756",    # seagrass      Weakly Supervised Seafloor Segmentation for Seagrass Habitat Mapping in Side-Scan Sonar Im
    "q-bio/0605050", # seagrass      Spectrum of genetic diversity and networks of clonal organisms
    "1009.4797",     # seagrass      Extracting directed information flow networks: an application to genetics and semantics
    "2009.09924",    # seagrass      Multi-species Seagrass Detection and Classification from Underwater Images
    "2202.09967",    # heatwaves     A Deep Learning Model for Forecasting Global Monthly Mean Sea Surface Temperature Anomalie
    "2411.10307",    # heatwaves     Identifying companies and financial actors exposed to marine tipping points
    "2509.05043",    # heatwaves     Detecting extreme event-driven causality
    "2605.12639",    # heatwaves     OceanCBM: A Concept Bottleneck Model for Mechanistic Interpretability in Ocean Forecasting
    "2510.22330",    # heatwaves     Optimal Spatial Anomaly Detection
    "2412.15532",    # heatwaves     Improved Forecasts of Global Extreme Marine Heatwaves Through a Physics-guided Data-driven
    "2608.11545",    # heatwaves     DLESyM-Ocean: A Deep Learning Probabilistic Global Model for Simulating Present-Day Upper 
    "2307.08079",    # heatwaves     Flexible and efficient emulation of spatial extremes processes via variational autoencoder
    "2609.08241",    # heatwaves     EastAsiaClimateExtremes: An AI-Ready Dataset of Weekly Atmospheric and Oceanic Extremes ov
    "2509.10233",    # heatwaves     Wintertime Cross-correlational Structures between Sea Surface Temperature Anomaly and Atmo
    "2603.18319",    # heatwaves     Marine Heatwaves in the Arabian Sea: Drivers and Impacts on Atmospheric Circulation and Ex
    "2509.09628",    # heatwaves     Arctic Oscillation Modulation of Winter Air-Sea Coupling in the East/Japan Sea: Persistenc
    "2501.05731",    # sst           Diving Deep: Forecasting Sea Surface Temperatures and Anomalies
    "1705.05228",    # sst           Predicting regional and pan-Arctic sea ice anomalies with kernel analog forecasting
    "2607.01781",    # sst           Is the 2026 East Asia Summer Extreme Heat Forecast Credible?
    "0910.5296",     # sst           Multivariate forecast of winter monsoon rainfall in India using SST anomaly as a predictor
    "2404.15419",    # sst           Using Deep Learning to Identify Initial Error Sensitivity for Interpretable ENSO Forecasts
    "2305.11901",    # sst           Long-lead forecasts of wintertime air stagnation index in southern China using oceanic mem
    "2406.08694",    # sst           On the archetypal `flavours', indices and teleconnections of ENSO revealed by global sea s
    "2010.00399",    # sst           Analyzing Koopman approaches to physics-informed machine learning for long-term sea-surfac
    "2004.13105",    # sst           A Bayesian approach to regional decadal predictability: Sparse parameter estimation in hig
    "2605.25436",    # sst           Lagged sea-surface-temperature precursors of the leading PM2.5 mode in China
    "1609.04682",    # sst           Modelling spatial heteroskedasticity by volatility modulated moving averages
    "physics/0509177", # sst           Anomalous Gulf Heating and Hurricane Katrinas Rapid Intensification
    "2509.17015",    # sst           A data-driven global ocean forecasting model with sub-daily and eddy-resolving resolution
    "2212.14025",    # sst           Forecasting the El Niño type well before the spring predictability barrier
    "2409.05369",    # sst           CAS-Canglong: A skillful 3D Transformer model for sub-seasonal to seasonal global sea surf
    "1909.03789",    # sst           Complexity based approach for El Nino magnitude forecasting before the 'spring predictabil
    "2604.03357",    # sst           Multidecadal Cycles of the Climatic Index: Sunspots that Affect North and Northeast of Bra
    "2510.25563",    # sst           Leveraging an Atmospheric Foundational Model for Subregional Sea Surface Temperature Forec
    "2305.01110",    # sst           Upwards Tropospheric Influence on Tropical Stratospheric Upwelling
    "2503.01117",    # sst           Gulf Stream contribution to recent North Pacific warming
    "2409.13841",    # sst           Comparación de las variables físicas que influyen en la rápida intensificación de los cicl
    "2503.23953",    # sst           Skilful global seasonal predictions from a machine learning weather model trained on reana
    "2603.16312",    # sst           CNN-based forecasting of early winter NAO using sea surface temperature
    "2009.07955",    # sst           Discovering causal factors of drought in Ethiopia
    "2603.24488",    # sst           The forgotten role of wave dynamics in modulating the low cloud response to warm pool warm
    "2602.03347",    # sst           Addressing the World War 2 Warm Anomaly in HadSST.4.2.0.0
    "2512.04698",    # sst           Rotational and Irrotational Wind Forcing as dual drivers of El Nino Southern Oscillation v
    "2408.06262",    # sst           DUNE: A Machine Learning Deep UNet++ based Ensemble Approach to Monthly, Seasonal and Annu
    "2603.16272",    # sst           Probabilistic reconstruction of global sea surface temperature using generative diffusion 
    "chao-dyn/9911012", # sst           Forecasting the SST space-time variability of the Alboran Sea with genetic algorithms
    "2201.08289",    # sst           A Dataset of Hourly Sea Surface Temperature From Drifting Buoys
    "1912.02100",    # sst           Current-Generating Mechanism for El Niño & La Niña, an Data Evidence from Integrated ESMD 
    "2509.06457",    # sst           Seasonal forecasting using the GenCast probabilistic machine learning model
    "1607.01008",    # sst           Cholera forecast for Dhaka, Bangladesh, with the 2016 El Niño
    "2305.02319",    # sst           Wavelet Coherence Of Total Solar Irradiance and Atlantic Climate
    "1709.07146",    # sst           Redefining climate index with sea surface temperature of key area can better express atmos
    "2610.03596",    # larvae        Flow regime determines whether larval settlement hydrodynamics are governed by swimming sp
    "2401.09513",    # larvae        Role of Upwelling on Larval Dispersal and Productivity of Gooseneck Barnacle Populations i
    "1407.6920",     # larvae        Hydrodynamic provinces and oceanic connectivity from a transport network help designing ma
    "1108.1558",     # larvae        Role of self-propulsion of marine larvae on their probability of contact with a protruding
    "2304.09442",    # larvae        Tuna and billfish larval distributions in a warming ocean
    "1902.03977",    # larvae        MPA network design based on graph network theory and emergent properties of larval dispers
    "2206.07187",    # larvae        Calculating the timing and probability of arrival for sea lice dispersing between salmon f
    "2411.17316",    # larvae        Hydrodynamics of flow sensing in plankton
    "1304.6319",     # larvae        Larval dispersal of intertidal organisms and the influence of coastline geography
    "1802.02743",    # larvae        Crossroads of the mesoscale circulation
    "2008.07620",    # larvae        Persistent meanders and eddies lead to a quasi-steady Lagrangian transport pattern in a we
    "1503.02846",    # tipping       Generalized modeling of empirical social-ecological systems
    "2112.09410",    # tipping       Stochastic 0-dimensional Biogeochemical Flux Model: Effect of temperature fluctuations on 
    "2210.01100",    # tipping       SPRAT: A Spatially-Explicit Marine Ecosystem Model Based on Population Balance Equations
    "2604.14759",    # tipping       Beyond the Critical Depth: The Metabolic and Physical Drivers of Phytoplankton Persistence
    "2401.10309",    # tipping       Visualizing driving forces of spatially extended systems using the recurrence plot framewo
    "2112.12880",    # tipping       Vegetation Impact on Atmospheric Moisture Transport under Increasing Land-Ocean Temperatur
    "1910.12042",    # tipping       Emergence of cascading dynamics in interacting tipping elements of ecology and climate
    "2604.24236",    # tipping       Deep Learning-Enabled Dissolved Oxygen Sensing in Biofouling Environments for Ocean Monito
    "2601.13678",    # tipping       A stable hothouse triggered by a tipping mechanism
    "2606.17553",    # tipping       SpatioTemporal Causal Network Diagnostics for Geographic Tipping Point Early Warning
    "2403.04947",    # kelp          Langmuir turbulence in suspended kelp farms
    "2501.14001",    # kelp          Enhancing kelp forest detection in remote sensing images using crowdsourced labels with Mi
    "2509.26121",    # kelp          Side Scan Sonar-based SLAM for Autonomous Algae Farm Monitoring
    "2312.13844",    # kelp          Dynamics and fluid-structure interaction in turbulent flows within and above flexible cano
    "1801.08522",    # kelp          Floating Forests: Quantitative Validation of Citizen Science Data Generated From Consensus
    "2608.24594",    # kelp          Comparative Assessment of Deep Learning Architectures for Underwater Subsurface Kelp Fores
    "2211.03937",    # kelp          From fat droplets to floating forests: cross-domain transfer learning using a PatchGAN-bas
    "2611.00763",    # kelp          The MASSIMAL Dataset: UAV Hyperspectral Images and Ground Truth Observations for Coastal H
    "1211.2753",     # kelp          A neutral model can explain geographic patterns of sexual and asexual individuals
    "2306.10953",    # acidification The Impact of Rising Ocean Acidification Levels on Fish Migration
    "2110.01701",    # acidification Multiscale Mechanical Consequences of Ocean Acidification for Cold-Water Corals
    "2312.07306",    # acidification Interactive effects of multiple stressors in coastal ecosystems
    "2509.01019",    # acidification AI-driven Dispensing of Coral Reseeding Devices for Broad-scale Restoration of the Great B
    "2610.03888",    # acidification REACT: Physically and Chemically Consistent Reconstruction of Marine Active Tracers
    "1702.01217",    # fisheries     Assessing of a portion of the Pacific Thunnus albacares stock: Ahi in the Main Hawaiian Is
    "1610.03653",    # fisheries     Dynamic patterns of overexploitation in fisheries
    "1804.03353",    # fisheries     Evaluating the role of data quality when sharing information in hierarchical multi-stock a
    "1403.2812",     # fisheries     Consequences of fleet diversification in managed and unmanaged fisheries
    "1501.03131",    # fisheries     Hazard function models to estimate mortality rates affecting fish populations with applica
    "1501.06145",    # fisheries     Effects of Marine Protected Areas on Overfished Fishing Stocks with Multiple Stable States
    "cs/0202004",    # fisheries     A Qualitative Dynamical Modelling Approach to Capital Accumulation in Unregulated Fisherie
    "2601.09914",    # fisheries     The behavioral effects of index insurance in fisheries
    "1312.6450",     # fisheries     ss3sim: An R package for fisheries stock assessment simulation with Stock Synthesis
    "1110.6413",     # fisheries     A pulse fishery model with closures as function of the catch: Conditions for sustainabilit
    "1405.4696",     # fisheries     Experiences in Bayesian Inference in Baltic Salmon Management
    "2308.03403",    # fisheries     Towards Machine Learning-based Fish Stock Assessment
    "2403.17446",    # fisheries     Cost-benefit analysis of ecosystem modelling to support fisheries management
    "2004.01000",    # fisheries     A Bayesian approach to recover the theoretical temperature-dependent hatch date distributi
    "2209.06944",    # fisheries     Bioeconomic analysis of harvesting within a predator-prey system: A case study in the Ches
    "2312.01646",    # fisheries     Enhancing data-limited assessments with random effects: A case study on Korea chub mackere
    "1609.06052",    # fisheries     Choosing the observational likelihood in state-space stock assessment models
    "1412.0199",     # fisheries     Maximum sustainable yield from interacting fish stocks in an uncertain world: two policy c
    "2202.06206",    # fisheries     Fluctuation scaling in Lévy-stable recruitment of marine fishes in randomly varying enviro
    "1903.02795",    # fisheries     Combining sale records of landings and fishers knowledge for predicting metiers in a small
    "2309.09326",    # fisheries     Experiential-Informed Data Reconstruction for Fishery Sustainability and Policies in the A
    "2301.05782",    # fisheries     Evaluating the sustainability of a de facto harvest strategy for British Columbia's Spot P
    "2211.04730",    # fisheries     Inferring the ecology of north-Pacific albacore tuna from catch-and-effort data
    "2006.14357",    # fisheries     Hierarchical stock assessment methods improve management performance in multi-species, dat
    "2603.27368",    # fisheries     Size-Selective Threshold Harvesting under Nonlocal Crowding and Exogenous Recruitment
    "1509.01434",    # fisheries     Global evidence for non-random dynamics in fish recruitment
    "2010.11010",    # fisheries     Complex data labeling with deep learning methods: Lessons from fisheries acoustics
    "2103.07032",    # fisheries     Impulsive fishery resource transporting strategies based on an open-ended stochastic growt
    "2501.05618",    # fisheries     Introducing the generalized gamma distribution: a flexible distribution for index standard
    "2504.16952",    # benthic       Last-layer committee machines for uncertainty estimations of benthic imagery
    "2006.11453",    # benthic       Towards Adaptive Benthic Habitat Mapping
    "2603.04056",    # benthic       Long-Term Visual Localization in Dynamic Benthic Environments: A Dataset, Footprint-Based 
    "2411.08712",    # benthic       High-resolution optical and acoustic remote sensing datasets of the Puck Lagoon, Southern 
    "2511.17627",    # benthic       An Ecologically-Informed Deep Learning Framework for Interpretable and Validatable Habitat
    "2105.11598",    # benthic       Feature Space Exploration For Planning Initial Benthic AUV Surveys
    "1909.03376",    # benthic       Dynamics of a Reaction-Diffusion Benthic-Drift Model with Strong Allee Effect Growth
    "2608.17561",    # benthic       Leveraging existing sparse point annotations for benthic imagery dense segmentation
    "2608.23215",    # benthic       BenthicDINO: Physics-Informed Self-Distillation for View-Invariant Side-Scan Sonar Represe
    "2507.21665",    # benthic       Automated Detection of Antarctic Benthic Organisms in High-Resolution In Situ Imagery to A
    "2510.04876",    # benthic       BenthiCat: An opti-acoustic dataset for advancing benthic classification and habitat mappi
    "2405.05241",    # benthic       BenthicNet: A global compilation of seafloor images for deep learning applications
    "2303.03943",    # benthic       CUREE: A Curious Underwater Robot for Ecosystem Exploration
    "2409.06618",    # benthic       Hierarchical Multi-Label Classification with Missing Information for Benthic Habitat Image
    "2007.00114",    # benthic       FathomNet: An underwater image training database for ocean exploration and discovery
    "2611.34218",    # benthic       GeoCAM: Self-Supervised Sonar-Optical Representation Learning via Geographic Overlap Super
    "2611.09740",    # benthic       Zero-Shot Benchmarking of Unified Multimodal Models for Shallow-Water UAV Image Distortion
    "2608.23479",    # benthic       Geometry-Driven Opti-Acoustic Co-Registration and View-Invariant Reflectivity Mapping for 
    "2212.01244",    # plankton      Rate-induced tipping can trigger plankton blooms
    "2208.02332",    # plankton      Towards Generating Large Synthetic Phytoplankton Datasets for Efficient Monitoring of Harm
    "2303.08744",    # plankton      Towards Phytoplankton Parasite Detection Using Autoencoders
    "2307.06234",    # plankton      Forward hysteresis and Hopf bifurcation in an NPZD model with application to harmful algal
    "2211.04197",    # plankton      Surface light modulation by sea ice and phytoplankton survival in a convective flow model
    "2106.08227",    # plankton      Trait-based numerical model for mixotrophic phytoplankton and application in Singapore wat
    "2508.07942",    # plankton      Discrete Dynamics of a Phytoplankton-Zooplankton Model with Toxin-Mediated Interactions
    "0705.3724",     # plankton      Resonance and frequency-locking phenomena in spatially extended phytoplankton-zooplankton 
    "2503.21963",    # plankton      Coupling plankton and cholera dynamics: insights into outbreak prediction and practical di
    "2410.20757",    # plankton      Deciphering culprits for cyanobacterial blooms and lake vulnerability in north-temperate l
    "2508.02400",    # plankton      Assimilation of machine learning-predicted nitrate to improve the quality of phytoplankton
    "2603.08861",    # plankton      Geometric early warning indicator from stochastic separatrix structure in a random two-sta
    "2510.02763",    # plankton      Fusing Multi- and Hyperspectral Satellite Data for Harmful Algal Bloom Monitoring with Sel
    "1909.04334",    # plankton      Stirring, mixing, growing: microscale processes change larger scale phytoplankton dynamics
    "2405.04372",    # plankton      Explainable machine learning for predicting shellfish toxicity in the Adriatic Sea using l
    "1909.05577",    # plankton      Ecosystem-level stabilizing effects of biodiversity via nutrient-diversity feedbacks in mu
    "2009.03221",    # plankton      Analysis and Simulation of a Novel Run-and-Tumble Model with Autochemotaxis
    "2303.03707",    # plankton      Hybrid quantum-classical convolutional neural network for phytoplankton classification
    "q-bio/0607016", # plankton      Toxin-allelopathy among phytoplankton species prevents competitive exclusion
    "2210.11364",    # plankton      Local intraspecific aggregation in phytoplankton model communities: spatial scales of occu
    "1711.06880",    # plankton      Sustenance of phytoplankton in the subpolar North Atlantic during the winter through patch
    "2109.13418",    # plankton      Diversity of growth rates maximizes phytoplankton productivity in an eddying ocean
    "1212.5420",     # plankton      A solution to the evolution-related Truscott-Brindley model for the generalized phytoplank
    "2111.01688",    # plankton      Three-dimensional turbulence effects on plankton dynamics behind an obstacle
    "2606.27168",    # plankton      Deep learning model emulators for marine biogeochemistry forecasting from days to decades
    "1412.0517",     # mangroves     Ecuador's mangrove forest carbon stocks: A spatiotemporal analysis of living carbon holdin
    "1405.6944",     # mangroves     Simulated effects of site salinity and inundation on long-term growth trajectory and carbo
    "1412.0722",     # mangroves     Creation of a high spatiotemporal resolution global database of continuous mangrove forest
    "2208.00900",    # mangroves     Salinity-induced limits to Mangrove canopy height and diversity
    "1611.00307",    # mangroves     Global carbon stocks and potential emissions due to mangrove deforestation from 2000 to 20
    "1607.00434",    # mangroves     The carbon holdings of northern Ecuador's mangrove forests
    "1807.01834",    # mangroves     Towards a facile method to protect shorelines
    "2110.00182",    # mangroves     Economic valuation of tourism of the Sundarban Mangroves, Bangladesh
    "2611.33369",    # mangroves     Benchmarking Segmentation Models for Scalable Mangrove Mapping with Sentinel-1/2 Imagery
    "2010.07173",    # mangroves     Laboratory Study of Wave Attenuation by Mangrove Forest
    "2010.07148",    # mangroves     Laboratory Study of Turbulent Kinetic Energy within Mangrove Forest under Waves
    "2411.11918",    # mangroves     Artificial Intelligence Mangrove Monitoring System Based on Deep Learning and Sentinel-2 S
    "2606.11653",    # mangroves     Modelling Wave Attenuation by Mangroves: Effects of Root Morphology and Sea-Level Rise
    "2410.05443",    # mangroves     A Deep Learning-Based Approach for Mangrove Monitoring
    "2101.00967",    # mangroves     A Predictive Model for Geographic Distributions of Mangroves
    "2403.03313",    # protected     Effects of Marine Reserve Creation in Single Species and Prey-Predator Models
    "2309.02323",    # protected     Projections of Economic Impacts of Climate Change on Marine Protected Areas: Palau, the Gr
    "1602.05723",    # protected     The effects of marine protected areas over time and species dispersal potential: A quantit
    "2210.03890",    # protected     Matching Estimators of Causal Effects in Clustered Observational Studies with Application 
    "2410.21213",    # protected     Spatial causal inference in the presence of preferential sampling to study the impacts of 
    "2601.20563",    # protected     Sustainable and Optimal Harvesting in a Seasonally Harvested Fishery with a Marine Protect
    "2301.09951",    # protected     Spatial regression modeling via the R2D2 framework
    "2602.21414",    # protected     The Influence of Exclusion Zones on the Coexistence of Predator and Prey with an Allee Eff
    "2002.06008",    # protected     Material and debris transport patterns in Moreton Bay, Australia: The influence of Lagrang
    "2211.05124",    # protected     AEROS: Oceanographic Hyperspectral Imaging and Argos-Tracking CubeSat
    "1307.1581",     # protected     Optimal placement of Marine Protected Areas
    "2504.18181",    # protected     Unveiling 3D Ocean Biogeochemical Provinces in the North Atlantic: A Systematic Comparison
    "2603.08189",    # protected     Modeling the Senegalese artisanal fisheries migrations
    "1510.07502",    # reef-fish     Stochastic density effects on adult fish survival and implications for population fluctuat
    "2605.10449",    # reef-fish     Automated high-frequency quantification of fish communities and biomass using computer vis
    "1511.09067",    # reef-fish     Sparse Coral Classification Using Deep Convolutional Neural Networks
    "2509.17406",    # reef-fish     Real-Time Fish Detection in Indonesian Marine Ecosystems Using Lightweight YOLOv10-nano Ar
    "2112.14513",    # reef-fish     Spatial Distribution Patterns of Clownfish in Recirculating Aquaculture Systems
    "1908.05489",    # reef-fish     Deep learning for Plankton and Coral Classification
    "2609.32568",    # reef-fish     Spall Failure of Coral Skeleton beneath Gas-Laden Canopies: An Idealized Blast-Fishing Mod
    "2601.12244",    # reef-fish     A Comprehensive Review of Bio-Inspired Approaches to Coordination, Communication, and Syst
    "2311.18453",    # reef-fish     Implementing Sustainable Tourism practices in luxury resorts of Maldives: Sustainability p
    "2506.09506",    # reef-fish     Dynamic Sub-region Search in Homogeneous Collections Using CLIP
    "2505.13309",    # reef-fish     eStonefish-Scenes: A Sim-to-Real Validated and Robot-Centric Event-based Optical Flow Data
    "2509.12682",    # reef-fish     A Comparative Study of YOLOv8 to YOLOv11 Performance in Underwater Vision Tasks
    "2602.04689",    # ocean-ml      Static and auto-regressive neural emulation of phytoplankton biomass dynamics from physica
    "2512.03606",    # ocean-ml      Observation-driven correction of numerical weather prediction for marine winds
    "2505.10191",    # ocean-ml      LanTu: Dynamics-Enhanced Deep Learning for Eddy-Resolving Ocean Forecasting
    "2608.16070",    # ocean-ml      OceanLight: Efficient Global Ocean Forecasting via Geometry-Adaptive Unstructured Mesh Rep
    "2509.00015",    # ocean-ml      MedFormer: a data-driven model for forecasting the Mediterranean Sea
    "2505.24429",    # ocean-ml      Deep Learning Weather Models for Subregional Ocean Forecasting: A Case Study on the Canary
    "2210.08877",    # ocean-ml      Data-Driven Short-Term Daily Operational Sea Ice Regional Forecasting
    "2305.09468",    # ocean-ml      Graph-Based Deep Learning for Sea Surface Temperature Forecasts
    "2611.17704",    # ocean-ml      An AI-enabled high-resolution chlorophyll-a forecasting model that outperforms the operati
    "2505.10894",    # ocean-ml      CTP: A hybrid CNN-Transformer-PINN model for ocean front forecasting
    "2405.15412",    # ocean-ml      Data-driven Global Ocean Modeling for Seasonal to Decadal Prediction
    "2603.29200",    # ocean-ml      Improving Ensemble Forecasts of Abnormally Deflecting Tropical Cyclones with Fused Atmosph
    "2511.18732",    # ocean-ml      OceanForecastBench: A Benchmark Dataset for Data-Driven Global Ocean Forecasting
    "2107.09483",    # ocean-ml      Significant Wave Height Prediction based on Wavelet Graph Neural Network
    "2512.22152",    # ocean-ml      Neural ocean forecasting from sparse satellite-derived observations: a case-study for SSH 
    "2609.16288",    # ocean-ml      Drift Field Net: Learning Ocean Lagrangian advection fields from in-situ and satellite obs
    "2311.15001",    # ocean-ml      A Deep-learning Real-time Bias Correction Method for Significant Wave Height Forecasts in 
    "2411.10010",    # ocean-ml      DeepMedcast: A Deep Learning Method for Generating Intermediate Weather Forecasts among Mu
    "2108.00164",    # ocean-ml      Strengthening of Indian Ocean teleconnections permits predictions of springtime rainfall i
    "2503.19502",    # ocean-ml      Towards Long-Range ENSO Prediction with an Explainable Deep Learning Model
    "2308.11814",    # ocean-ml      Evaluation of Deep Neural Operator Models toward Ocean Forecasting
    "2509.10494",    # ocean-ml      DeepSeasons: a Deep Learning scale-selecting approach to Seasonal Forecasts
]

"""
    demo_config(dir; prefix, dataset, shared) -> String

Write a working config into `dir`: config.toml with its data in `dir`, its content from the
checkout, Qdrant collections named from `prefix`, `dataset` as its `[dataset]` and `shared`, when
given, as its `[shared]`. Returns its path.
"""
function demo_config(dir::AbstractString; prefix::AbstractString, dataset::AbstractDict, shared::AbstractDict = Dict{String,Any}())
    t = TOML.parsefile(joinpath(DEMO, "config.toml"))
    t["data_dir"] = joinpath(dir, "data")
    t["content_dir"] = joinpath(DEMO, "content")
    t["collection_prefix"] = prefix
    t["dataset"] = dataset
    isempty(shared) || (t["shared"] = merge(get(t, "shared", Dict{String,Any}()), shared))
    mkpath(dir)
    path = joinpath(dir, "config.toml")
    open(io -> TOML.print(io, t), path, "w")
    return path
end
